param([switch]$CurrentUser)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$directory = Join-Path $env:ProgramData 'Microsoft\User Account Pictures'
$userFolder = $null
$registryPath = $null
if ($CurrentUser) {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $userFolder = Join-Path $env:ProgramData "RinSetup\AccountPictures\$sid"
    $registryPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AccountPicture\Users\$sid"
    $null = New-Item -ItemType Directory -Path $userFolder -Force
    if (-not (Test-Path -LiteralPath $registryPath)) {
        $null = New-Item -Path $registryPath -Force
    }
}
$picture = [Drawing.Image]::FromFile("$PSScriptRoot\profile.jpg")
try {
    $tiles = @(Get-ChildItem -LiteralPath $directory -File | Where-Object {
        $_.Name -match '^user(?:-\d+)?\.(?:png|bmp|jpe?g)$'
    })
    if (-not $tiles.Count) { throw 'Windows default account pictures were not found.' }
    foreach ($tile in $tiles) {
        $original = [Drawing.Image]::FromFile($tile.FullName)
        try {
            $format = $original.RawFormat
            $width = $original.Width
            $height = $original.Height
        } finally {
            $original.Dispose()
        }
        $output = [Drawing.Bitmap]::new($width, $height)
        try {
            $canvas = [Drawing.Graphics]::FromImage($output)
            try {
                $canvas.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $scale = [Math]::Max($width / $picture.Width, $height / $picture.Height)
                $scaledWidth = [single]($picture.Width * $scale)
                $scaledHeight = [single]($picture.Height * $scale)
                $frame = [Drawing.RectangleF]::new(($width - $scaledWidth) / 2, ($height - $scaledHeight) / 2,
                    $scaledWidth, $scaledHeight)
                $canvas.DrawImage($picture, $frame)
            } finally {
                $canvas.Dispose()
            }
            if ($CurrentUser) {
                $path = Join-Path $userFolder "Image$width.jpg"
                $output.Save($path, [Drawing.Imaging.ImageFormat]::Jpeg)
                $null = New-ItemProperty -LiteralPath $registryPath -Name "Image$width" -PropertyType String -Value $path -Force
            } else {
                $output.Save($tile.FullName, $format)
            }
        } finally {
            $output.Dispose()
        }
    }
} finally {
    $picture.Dispose()
}
