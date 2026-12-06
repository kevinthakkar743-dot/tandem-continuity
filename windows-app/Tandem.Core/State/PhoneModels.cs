namespace Tandem.Core.State;

public sealed record NotifActionItem(int Index, string Label, bool IsReply);

public sealed record NotificationItem(
    string Key,
    string Package,
    string App,
    string Title,
    string Text,
    DateTimeOffset Time,
    byte[]? PictureBytes,
    IReadOnlyList<NotifActionItem> Actions,
    bool Silent
);

public sealed record CallInfo(
    string State, // ringing, dialing, active, idle
    string? Number,
    string? Name,
    DateTimeOffset Since
)
{
    public string Title => !string.IsNullOrWhiteSpace(Name) ? Name! : (!string.IsNullOrWhiteSpace(Number) ? Number! : "Unknown");
}

public sealed record MediaInfo(
    string App,
    string Title,
    string Artist,
    bool Playing,
    byte[]? ArtBytes
);

public sealed record SecurityCodeItem(
    Guid Id,
    string Code,
    string Package,
    string App,
    string Title,
    string Key,
    DateTimeOffset ReceivedAt
);

public sealed record HandoffPage(
    string Url,
    string Title,
    string App,
    bool IsPrivate
);

public sealed record ClipItem(
    Guid Id,
    string? Text,
    byte[]? ImageBytes,
    string? Mime,
    bool FromPhone,
    DateTimeOffset Time
);

public sealed record RemoteFileEntry(
    string Name,
    string Path,
    bool IsDir,
    long Size,
    DateTimeOffset Modified
);
