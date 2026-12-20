# Mobile Idle Sim - serves the game to phones on your Wi-Fi.
# Started by "Start game server.bat". Close the window to stop.
# Plain Windows PowerShell 5.1: nothing to install.

$ErrorActionPreference = 'Stop'
$port = 8060
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = [System.IO.Path]::GetFullPath((Join-Path $here 'game'))
$types = @{
    '.html' = 'text/html; charset=utf-8'
    '.js'   = 'text/javascript'
    '.wasm' = 'application/wasm'
    '.pck'  = 'application/octet-stream'
    '.png'  = 'image/png'
    '.ico'  = 'image/x-icon'
}

# The PC's address on the home network (the adapter with a gateway).
function Get-LanAddress {
    try {
        $ips = @(Get-NetIPConfiguration |
            Where-Object { $_.IPv4DefaultGateway -ne $null -and $_.NetAdapter.Status -eq 'Up' } |
            ForEach-Object { $_.IPv4Address.IPAddress })
        if ($ips.Count -gt 0) { return $ips }
    } catch {}
    return @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
        Where-Object { $_.AddressFamily -eq 'InterNetwork' -and -not $_.ToString().StartsWith('127.') } |
        ForEach-Object { $_.ToString() })
}

function Send-Response($stream, [int]$code, [string]$status, [hashtable]$headers, [byte[]]$body, [bool]$headOnly) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("HTTP/1.1 $code $status`r`n")
    foreach ($k in $headers.Keys) { [void]$sb.Append("${k}: $($headers[$k])`r`n") }
    [void]$sb.Append("Content-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
    $head = [System.Text.Encoding]::ASCII.GetBytes($sb.ToString())
    $stream.Write($head, 0, $head.Length)
    if (-not $headOnly -and $body.Length -gt 0) { $stream.Write($body, 0, $body.Length) }
    $stream.Flush()
}

function Expand-Gzip([byte[]]$data) {
    $in = New-Object System.IO.MemoryStream(, $data)
    $gz = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
    $out = New-Object System.IO.MemoryStream
    $gz.CopyTo($out)
    $gz.Dispose()
    return $out.ToArray()
}

if (-not (Test-Path -LiteralPath (Join-Path $root 'index.html'))) {
    Write-Host "Can't find the game files in $root" -ForegroundColor Red
    Read-Host 'Press Enter to close'
    exit 1
}

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $port)
try {
    $listener.Start()
} catch {
    Write-Host "Port $port is busy. Is the server already running in another window?" -ForegroundColor Red
    Read-Host 'Press Enter to close'
    exit 1
}

Write-Host ''
Write-Host '  Mobile Idle Sim is on your Wi-Fi.' -ForegroundColor Green
Write-Host ''
Write-Host '  On your iPhone (same Wi-Fi), open Safari and go to:'
foreach ($ip in Get-LanAddress) { Write-Host ("      http://{0}:{1}" -f $ip, $port) -ForegroundColor Yellow }
Write-Host ''
Write-Host '  If Windows asks about the firewall, click Allow.'
Write-Host '  Leave this window open while you play. Close it to stop.'
Write-Host ''

while ($true) {
    $client = $listener.AcceptTcpClient()
    try {
        $client.ReceiveTimeout = 3000   # a phone that opens a connection and sends nothing can't stall the server
        $client.SendTimeout = 60000
        $stream = $client.GetStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 4096, $true)
        $request = $reader.ReadLine()
        if ([string]::IsNullOrEmpty($request)) { continue }
        $acceptGzip = $false
        while ($true) {
            $h = $reader.ReadLine()
            if ([string]::IsNullOrEmpty($h)) { break }
            if ($h -match '^Accept-Encoding:.*gzip') { $acceptGzip = $true }
        }
        $parts = $request.Split(' ')
        $method = $parts[0]
        $path = [System.Uri]::UnescapeDataString(($parts[1] -split '\?')[0])
        if ($path -eq '/') { $path = '/index.html' }
        $file = [System.IO.Path]::GetFullPath((Join-Path $root $path.TrimStart('/')))
        $inside = $file.StartsWith($root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)
        $type = $types[[System.IO.Path]::GetExtension($file).ToLower()]
        if (-not $type) { $type = 'application/octet-stream' }
        $headers = @{ 'Content-Type' = $type; 'Cache-Control' = 'no-cache' }
        $headOnly = ($method -eq 'HEAD')

        if ($inside -and (Test-Path -LiteralPath $file -PathType Leaf)) {
            Send-Response $stream 200 'OK' $headers ([System.IO.File]::ReadAllBytes($file)) $headOnly
        } elseif ($inside -and (Test-Path -LiteralPath ($file + '.gz') -PathType Leaf)) {
            # The engine ships gzipped; browsers unpack it themselves.
            $gz = [System.IO.File]::ReadAllBytes($file + '.gz')
            if ($acceptGzip) {
                $headers['Content-Encoding'] = 'gzip'
                Send-Response $stream 200 'OK' $headers $gz $headOnly
            } else {
                Send-Response $stream 200 'OK' $headers (Expand-Gzip $gz) $headOnly
            }
        } else {
            Send-Response $stream 404 'Not Found' @{ 'Content-Type' = 'text/plain' } ([System.Text.Encoding]::ASCII.GetBytes('Not found')) $headOnly
        }
        Write-Host ("  {0} {1}" -f $method, $path) -ForegroundColor DarkGray
    } catch {
        # A dropped connection is normal on Wi-Fi; keep serving.
    } finally {
        $client.Close()
    }
}
