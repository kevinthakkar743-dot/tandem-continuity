using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json;
using Tandem.Core.Protocol;

namespace Tandem.Core.State;

/// <summary>
/// Local loopback HTTP hook (127.0.0.1:47810) authenticated by a per-user bearer token
/// in %AppData%\Tandem\approval.token so Windows AI coding agents (Claude Code, Codex, Cursor, etc.)
/// can request one-tap Allow / Deny approvals on the paired Android phone.
/// </summary>
public sealed class AgentApprovalServer : IDisposable
{
    public const int Port = 47810;

    private readonly PhoneSession _session;
    private readonly string _token;
    private readonly HttpListener _listener = new();
    private readonly ConcurrentDictionary<string, TaskCompletionSource<string>> _pending = new();
    private CancellationTokenSource? _cts;

    public AgentApprovalServer(PhoneSession session)
    {
        _session = session;
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Tandem");
        Directory.CreateDirectory(dir);
        var tokenPath = Path.Combine(dir, "approval.token");
        _token = File.Exists(tokenPath)
            ? File.ReadAllText(tokenPath).Trim()
            : Convert.ToHexString(TandemCrypto.RandomBytes(24)).ToLowerInvariant();
        if (!File.Exists(tokenPath)) File.WriteAllText(tokenPath, _token);

        _session.AgentApprovalDecision += (id, decision) =>
        {
            if (_pending.TryRemove(id, out var tcs))
                tcs.TrySetResult(decision);
        };
    }

    public void Start()
    {
        try
        {
            _cts = new CancellationTokenSource();
            _listener.Prefixes.Add($"http://127.0.0.1:{Port}/");
            _listener.Start();
            _ = Task.Run(() => ServeLoopAsync(_cts.Token));
        }
        catch
        {
            // Port already bound or restricted; non-fatal.
        }
    }

    private async Task ServeLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && _listener.IsListening)
        {
            try
            {
                var ctx = await _listener.GetContextAsync().ConfigureAwait(false);
                _ = Task.Run(() => HandleRequestAsync(ctx, ct), ct);
            }
            catch
            {
                break;
            }
        }
    }

    private async Task HandleRequestAsync(HttpListenerContext ctx, CancellationToken ct)
    {
        try
        {
            var auth = ctx.Request.Headers["Authorization"];
            if (auth != $"Bearer {_token}")
            {
                ctx.Response.StatusCode = 401;
                ctx.Response.Close();
                return;
            }

            using var reader = new StreamReader(ctx.Request.InputStream, Encoding.UTF8);
            var body = await reader.ReadToEndAsync(ct).ConfigureAwait(false);
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;

            var id = Guid.NewGuid().ToString("N");
            var agent = root.TryGetProperty("agent", out var a) ? a.GetString() ?? "AI Agent" : "AI Agent";
            var summary = root.TryGetProperty("summary", out var s) ? s.GetString() ?? "Action requested" : "Action requested";
            var detail = root.TryGetProperty("detail", out var d) ? d.GetString() ?? "" : "";

            var tcs = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            _pending[id] = tcs;

            await _session.SendJsonAsync(new { t = "approval_request", id, agent, summary, detail }).ConfigureAwait(false);

            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3));
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, timeout.Token);
            using var reg = linked.Token.Register(() => tcs.TrySetResult("timeout"));

            var decision = await tcs.Task.ConfigureAwait(false);
            _pending.TryRemove(id, out _);

            var resp = JsonSerializer.SerializeToUtf8Bytes(new { decision });
            ctx.Response.ContentType = "application/json";
            ctx.Response.StatusCode = 200;
            await ctx.Response.OutputStream.WriteAsync(resp, ct).ConfigureAwait(false);
            ctx.Response.Close();
        }
        catch
        {
            try { ctx.Response.StatusCode = 500; ctx.Response.Close(); } catch { }
        }
    }

    public void Dispose()
    {
        try { _cts?.Cancel(); } catch { }
        try { _listener.Stop(); _listener.Close(); } catch { }
    }
}
