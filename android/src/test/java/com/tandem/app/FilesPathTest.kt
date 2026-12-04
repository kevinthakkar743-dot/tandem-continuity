package com.tandem.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File
import java.nio.file.Files as NioFiles

class FilesPathTest {
    @Test fun confinesPathsToRoot() {
        val root = NioFiles.createTempDirectory("root").toFile().canonicalFile
        val outside = NioFiles.createTempDirectory("outside").toFile().canonicalFile
        File(root, "DCIM").mkdirs()
        NioFiles.createSymbolicLink(File(root, "escape").toPath(), outside.toPath())

        assertEquals(root, Files.resolve(root.path, root))
        assertEquals(File(root, "DCIM"), Files.resolve("${root.path}/DCIM", root))
        assertEquals(File(root, "DCIM/new.txt"), Files.resolve("${root.path}/DCIM/new.txt", root)) // Not there yet: fine.
        assertNull(Files.resolve("${root.path}/../etc", root))
        assertNull(Files.resolve("${root.path}/DCIM/../../x", root))
        assertNull(Files.resolve("DCIM", root))
        assertNull(Files.resolve("/etc/passwd", root))
        assertNull(Files.resolve("${root.path}/escape", root)) // Symlink pointing outside.
        assertNull(Files.resolve("${root.path}/escape/file", root))
        assertNull(Files.resolve("${root.path}x/DCIM", root)) // Sibling with the same prefix.
    }
}
