function Enter-LabLock {
    param([string]$Directory)
    $path = [IO.Path]::Combine($Directory, '.lab.lock')
    try {
        return [IO.FileStream]::new($path, [IO.FileMode]::OpenOrCreate,
            [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        $failure = $_.Exception.GetBaseException()
        # Windows sharing and lock violations have distinct Win32 error codes.
        if ($failure -is [IO.IOException] -and ($failure.HResult -band 0xffff) -in 32, 33) {
            Throw-LabError lock_held 'Another lab operation holds the lock.' 'Wait for that operation to finish, then retry.'
        }
        Throw-LabError runtime_error 'Could not open the lab lock.' 'Check the lock directory and its permissions.'
    }
}

function Exit-LabLock {
    param([IO.FileStream]$Lock)
    # Keep the lock file in place so all callers open the same file.
    $Lock.Dispose()
}
