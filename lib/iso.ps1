function New-LabSeedIso {
    param([string]$SourceDirectory, [string]$OutputPath, [string]$VolumeName = 'cidata')
    if (-not ('Lab.IsoStream' -as [type])) {
        $null = Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace Lab {
    public static class IsoStream {
        public static void Copy(object source, Stream destination, long expectedLength) {
            var stream = (IStream)source;
            var buffer = new byte[65536];
            IntPtr count = Marshal.AllocHGlobal(sizeof(int));
            try {
                while (expectedLength > 0) {
                    int requested = (int)Math.Min(buffer.Length, expectedLength);
                    Marshal.WriteInt32(count, 0);
                    stream.Read(buffer, requested, count);
                    int read = Marshal.ReadInt32(count);
                    if (read <= 0 || read > requested) throw new IOException("Incomplete ISO stream.");
                    destination.Write(buffer, 0, read);
                    expectedLength -= read;
                }
            } finally {
                Marshal.FreeHGlobal(count);
            }
        }
    }
}
'@
    }

    $fileSystem = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $root = $null
    $result = $null
    $image = $null
    $temporary = $OutputPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $fileSystem.FileSystemsToCreate = 3
        $fileSystem.FreeMediaBlocks = 0
        $fileSystem.VolumeName = $VolumeName
        $root = $fileSystem.Root
        $root.AddTree($SourceDirectory, $false)
        $result = $fileSystem.CreateResultImage()
        $image = $result.ImageStream
        $acl = [Security.AccessControl.FileSecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        Add-LabPrivateFileRules $acl
        $stream = [IO.FileStream]::new($temporary, [IO.FileMode]::CreateNew,
            [Security.AccessControl.FileSystemRights]::Write, [IO.FileShare]::None, 4096,
            [IO.FileOptions]::None, $acl)
        try {
            [Lab.IsoStream]::Copy($image, $stream, ([long]$result.TotalBlocks * $result.BlockSize))
            $stream.Flush($true)
        } finally { $stream.Dispose() }
        Move-LabFileIntoPlace $temporary $OutputPath
    } finally {
        foreach ($object in @($image, $result, $root, $fileSystem)) {
            if ($null -ne $object) { $null = [Runtime.InteropServices.Marshal]::FinalReleaseComObject($object) }
        }
        [IO.File]::Delete($temporary)
    }
    return $null
}
