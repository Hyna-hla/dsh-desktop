# dsh-desktop helper: OS-level screen/OCR/mouse/keyboard control.
# Invoked by the dsh-desktop host plugin (outside the DSH sandbox).
#
# NOTE: keep this file ASCII-only; Windows PowerShell 5.1 reads BOM-less
# files as ANSI and multi-byte characters can corrupt strings. All text
# crossing the CLI boundary is base64-encoded UTF-8.
param(
  [Parameter(Mandatory = $true)][string]$Action,
  [string]$A1 = '', [string]$A2 = '', [string]$A3 = '', [string]$A4 = ''
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$cs = @'
using System;
using System.Runtime.InteropServices;
public static class Desk {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint data, UIntPtr extra);
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public InputUnion U; }
  [StructLayout(LayoutKind.Explicit)] public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
  [DllImport("user32.dll", SetLastError = true)] public static extern uint SendInput(uint n, INPUT[] pInputs, int cbSize);
  public const uint INPUT_KEYBOARD = 1;
  public const uint KEYEVENTF_KEYUP = 0x0002;
  public const uint KEYEVENTF_UNICODE = 0x0004;
  public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
  public const uint MOUSEEVENTF_LEFTUP = 0x0004;
  public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
  public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
  public const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
  public const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
  public static void KeyDown(ushort vk) { var i = new INPUT[1]; i[0].type = INPUT_KEYBOARD; i[0].U.ki.wVk = vk; SendInput(1, i, Marshal.SizeOf(typeof(INPUT))); }
  public static void KeyUp(ushort vk) { var i = new INPUT[1]; i[0].type = INPUT_KEYBOARD; i[0].U.ki.wVk = vk; i[0].U.ki.dwFlags = KEYEVENTF_KEYUP; SendInput(1, i, Marshal.SizeOf(typeof(INPUT))); }
  public static void UniChar(char c) { var i = new INPUT[2]; i[0].type = INPUT_KEYBOARD; i[0].U.ki.wVk = 0; i[0].U.ki.wScan = (ushort)c; i[0].U.ki.dwFlags = KEYEVENTF_UNICODE; i[1] = i[0]; i[1].U.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP; SendInput(2, i, Marshal.SizeOf(typeof(INPUT))); }
  public static void Click(uint down, uint up) { mouse_event(down, 0, 0, 0, UIntPtr.Zero); mouse_event(up, 0, 0, 0, UIntPtr.Zero); }
}
'@
Add-Type -TypeDefinition $cs

$VK = @{
  backspace = 0x08; tab = 0x09; enter = 0x0D; shift = 0x10; ctrl = 0x11; alt = 0x12
  pause = 0x13; capslock = 0x14; escape = 0x1B; space = 0x20; pageup = 0x21; pagedown = 0x22
  end = 0x23; home = 0x24; left = 0x25; up = 0x26; right = 0x27; down = 0x28; insert = 0x2D
  delete = 0x2E; win = 0x5B; apps = 0x5D
}

function Get-Vk([string]$key) {
  $k = $key.ToLowerInvariant()
  if ($VK.ContainsKey($k)) { return [uint16]$VK[$k] }
  if ($k -match '^f([1-9]|1[0-9]|2[0-4])$') { return [uint16](0x70 + [int]$Matches[1] - 1) }
  if ($k -match '^[a-z]$') { return [uint16]([int][char]$k.ToUpperInvariant()) }
  if ($k -match '^[0-9]$') { return [uint16](0x30 + [int]$k) }
  throw "unknown key: $key"
}

function Get-Screen {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  return @{ x = $b.X; y = $b.Y; w = $b.Width; h = $b.Height }
}

function Save-Shot([string]$path) {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Get-OcrWords {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
  function Await($task, $type) {
    $m = $asTaskGeneric.MakeGenericMethod($type)
    $t = $m.Invoke($null, @($task))
    $t.Wait(-1) | Out-Null
    $t.Result
  }
  [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
  [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
  [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
  $path = Join-Path $env:TEMP 'dsh-desktop-ocr.png'
  Save-Shot $path
  $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
  $stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
  $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
  $bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
  $engine = $null
  try { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() } catch {}
  if ($null -eq $engine) {
    $lang = New-Object Windows.Globalization.Language 'zh-CN'
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
  }
  if ($null -eq $engine) { throw 'OCR engine unavailable' }
  $result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
  $words = @()
  foreach ($line in $result.Lines) {
    foreach ($w in $line.Words) {
      $r = $w.BoundingRect
      $words += , @{ t = $w.Text; x = [int]$r.X; y = [int]$r.Y; w = [int]$r.Width; h = [int]$r.Height }
    }
  }
  return $words
}

function To-Json([object]$obj) {
  $json = $obj | ConvertTo-Json -Compress -Depth 6
  return $json
}

try {
  switch ($Action) {
    'screen' {
      $s = Get-Screen
      Write-Output (To-Json @{ ok = $true; x = $s.x; y = $s.y; width = $s.w; height = $s.h })
    }
    'shot' {
      if ($A1 -eq '') { throw 'shot: path required' }
      Save-Shot $A1
      $s = Get-Screen
      Write-Output (To-Json @{ ok = $true; path = $A1; width = $s.w; height = $s.h })
    }
    'ocr' {
      $words = Get-OcrWords
      $s = Get-Screen
      Write-Output (To-Json @{ ok = $true; width = $s.w; height = $s.h; count = $words.Count; words = $words })
    }
    'cursor' {
      $p = [System.Windows.Forms.Cursor]::Position
      Write-Output (To-Json @{ ok = $true; x = $p.X; y = $p.Y })
    }
    'click' {
      [int]$x = $A1; [int]$y = $A2
      [Desk]::SetCursorPos($x, $y) | Out-Null
      Start-Sleep -Milliseconds 60
      $button = if ($A3 -eq '') { 'left' } else { $A3.ToLowerInvariant() }
      $double = $A4 -eq '1'
      $down = $Desk::MOUSEEVENTF_LEFTDOWN; $up = $Desk::MOUSEEVENTF_LEFTUP
      if ($button -eq 'right') { $down = $Desk::MOUSEEVENTF_RIGHTDOWN; $up = $Desk::MOUSEEVENTF_RIGHTUP }
      elseif ($button -eq 'middle') { $down = $Desk::MOUSEEVENTF_MIDDLEDOWN; $up = $Desk::MOUSEEVENTF_MIDDLEUP }
      elseif ($button -ne 'left') { throw "unknown button: $button" }
      [Desk]::Click($down, $up)
      if ($double) { Start-Sleep -Milliseconds 80; [Desk]::Click($down, $up) }
      Write-Output (To-Json @{ ok = $true; x = $x; y = $y; button = $button; double = $double })
    }
    'drag' {
      [int]$x1 = $A1; [int]$y1 = $A2; [int]$x2 = $A3; [int]$y2 = $A4
      [Desk]::SetCursorPos($x1, $y1) | Out-Null
      Start-Sleep -Milliseconds 60
      [Desk]::mouse_event($Desk::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
      $steps = 20
      for ($i = 1; $i -le $steps; $i++) {
        $px = [int]($x1 + ($x2 - $x1) * $i / $steps)
        $py = [int]($y1 + ($y2 - $y1) * $i / $steps)
        [Desk]::SetCursorPos($px, $py) | Out-Null
        Start-Sleep -Milliseconds 12
      }
      [Desk]::mouse_event($Desk::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
      Write-Output (To-Json @{ ok = $true; from = @($x1, $y1); to = @($x2, $y2) })
    }
    'type' {
      if ($A1 -eq '') { throw 'type: base64 text required' }
      $text = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($A1))
      foreach ($ch in $text.ToCharArray()) {
        [Desk]::UniChar($ch)
        Start-Sleep -Milliseconds 15
      }
      Write-Output (To-Json @{ ok = $true; chars = $text.Length })
    }
    'press' {
      if ($A1 -eq '') { throw 'press: combo required' }
      $parts = $A1.ToLowerInvariant() -split '\+'
      $mods = @(); $main = $null
      foreach ($p in $parts) {
        $pt = $p.Trim()
        if ($pt -eq '') { continue }
        if ($pt -in @('ctrl', 'control', 'alt', 'shift', 'win', 'windows')) { $mods += $pt; continue }
        $main = $pt
      }
      if ($null -eq $main -and $mods.Count -eq 0) { throw "no keys in combo: $A1" }
      foreach ($m in $mods) { [Desk]::KeyDown((Get-Vk $m)) }
      if ($null -ne $main) {
        [Desk]::KeyDown((Get-Vk $main))
        Start-Sleep -Milliseconds 40
        [Desk]::KeyUp((Get-Vk $main))
      }
      [array]::Reverse($mods)
      foreach ($m in $mods) { [Desk]::KeyUp((Get-Vk $m)) }
      Write-Output (To-Json @{ ok = $true; combo = $A1 })
    }
    default { throw "unknown action: $Action" }
  }
  exit 0
} catch {
  Write-Output (To-Json @{ ok = $false; error = $_.Exception.Message })
  exit 1
}
