<#
.SYNOPSIS
    Installer Version Checker - Check your saved installers against the newest versions on winget, and download the new ones.

.DESCRIPTION
    PowerShell/WPF tool for checking saved installers against winget.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Installer Version Checker v<version>\" release folders, their zips and
                                        "Installer Version Checker.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Installer Version Checker

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Installer Version Checker v<version>".
$script:AppName     = 'Installer Version Checker'
$script:AppVersion  = '1.07'
$script:Description = 'PowerShell/WPF tool for checking saved installers against winget'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Installer-Version-Checker'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Installer-Version-Checker'   # taskbar ID; the shortcut made by New-InstallerVersionCheckerShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Installer Version Checker v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }


Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, Microsoft.VisualBasic, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}


# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look = 'Light'
        Folders = @()            # folders of installers
        Window = ''              # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -eq 'Folders') { $s.Folders = @($p.Value | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    # Folders is always written as a list (one folder must not turn into a plain string).
    $o = [pscustomobject]@{ Look = $script:Settings.Look; Folders = [object[]]@($script:Settings.Folders | Where-Object { $_ }); Window = $script:Settings.Window }
    try { ConvertTo-Json -InputObject $o -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}
# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows). Used from the next start.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:Palette = if ($script:Dark) {
    @{ Page = '#111619'; Card = '#182024'; Line = '#2A363C'; ScrollThumb = '#2A363C'; Ink = '#E4ECEF'; Soft = '#97A7AE'; Accent = '#3B8FD1'; AccentInk = '#FFFFFF'
       Field = '#0F1416'; Hover = '#202B30'; Select = '#1D3A52'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D'; Band = '#151C1F' }
} else {
    @{ Page = '#F3F6F8'; Card = '#FFFFFF'; Line = '#D7DFE4'; ScrollThumb = '#818D95'; Ink = '#1A2329'; Soft = '#56656E'; Accent = '#1F68A8'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Hover = '#ECF3F8'; Select = '#D6E6F4'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F'; Band = '#E9EFF3' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('IvcDwm' -as [type])) { Add-Type -Namespace '' -Name 'IvcDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][IvcDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes, tick boxes,
# drop-down lists and list rows.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <TextBox x:Name="MsgInput" Height="34" Margin="0,12,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $no.Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text. Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $box = $w.FindName('MsgInput'); $box.Visibility = 'Visible'; $box.Text = $Value
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; $w.Close() })
    $no.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ $box.Focus(); $box.SelectAll() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Installer-Version-Checker.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX



# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Installer Version Checker looks at the installers you keep (for setting up a PC again, say) and tells you which are out of date. It works out each one's program and version, looks the program up on winget (Windows' own list of programs and their newest versions), and can download the newest installer into the same folder for you.
## Folders
- Add folder... adds a folder of installers (folders inside it are looked through too); Remove folder takes it off the list (the files aren't touched).
- Reading a big folder or a NAS can take a while: a panel shows how many installers it has found so far, and Stop ends it.
- Found: .exe, .msi and .msix files.
- Look again reads the folders again after you've added or removed installers.
## Program and version
The version comes from the installer's name (such as "Notepad++ 8.5.0 Installer.exe" or "Git-2.40.0-64-bit.exe") or, when the name hasn't one, from the file's own details. The program's name comes from the file's details or its name.
If the version can't be found, the installer is marked "No version in its name": rename the file to include it (such as 7-Zip 23.01.exe) and press Check now.
## Showing
Show picks All, Out of date, Up to date or Not found. Find shows only the installers with all the words you type.

=== Checking
## Check now
Check now looks every installer up on winget (a few at a time; a bar shows how far it has got, and Stop ends it). The answers are remembered, so the list shows straight away next time with when it was checked. Check this one (on the right) checks just the picked installer, and Show in folder shows it in File Explorer.
- Out of date (amber): winget has a newer version, shown beside it.
- Up to date (green): yours is the newest, or newer than winget's.
- Not found on winget (grey): winget hasn't a program with that name. Change match... lets you search winget yourself and pick the right one, or mark it Not on winget so it isn't looked up again. Pick the right program in that list and press Use this one to keep it.
## The right match
The first match for each program is a best guess from its name; check the winget name shown on the right, and change it if it's wrong. Your choice is remembered for that program.

=== Downloading
## Download newest
Download newest asks winget for the newest installer and saves it in the same folder as the old one (it can take a minute; the bar shows it's working). It's named the way you named that installer, with the new version in place of the old ("Notepad++ 8.5.0 Installer x64.exe" becomes "Notepad++ 8.9.9.1 Installer x64.exe"; "Git-2.40.0-64-bit.exe" becomes "Git-2.56.1-64-bit.exe"). Each one follows its own old name, so different naming styles are all kept.
Before it's saved you can check the name and change it (As winget named it swaps to winget's own name, and Back to my naming swaps back), and choose whether the old installer goes to the Recycle Bin.
## Files kept beside it
Files kept beside the installer (a licence code in "Beyond Compare 5.2.4.32425 Code (Official).zip", say) can be given the new version too, and so can the file inside a zip that's named like the zip or has the version in its name; only names change, never what's in them.
- The box lists them: the ones with the same program and version in their names are ticked; others that look like they belong (the same first word, or the version) are listed unticked.
- Tick or untick any, change any new name, and Add a file... adds one it missed.
- Homepage opens the program's website.

=== More
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region CORE
# ---------------------------------------------------------------------------
#  A list row that updates itself when it changes (C#)
# ---------------------------------------------------------------------------
if (-not ('IvcCore.Installer' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Globalization;

namespace IvcCore {
public class Installer : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    public void Raise(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }

    public string Path { get; set; }
    public string FileName { get { return System.IO.Path.GetFileName(Path); } }
    public string Folder { get { return System.IO.Path.GetDirectoryName(Path); } }
    public long Size { get; set; }
    public DateTime Modified { get; set; }
    public string Product { get; set; }
    public string Version { get; set; }
    public string VersionFrom { get; set; }
    /// <summary>The program's name as winget gives it once matched (7-Zip, not 7 Zip), with this installer's version.</summary>
    public string Title { get { string n = string.IsNullOrEmpty(wname) ? Product : wname; return string.IsNullOrEmpty(Version) ? n : n + "  " + Version; } }
    public string Info {
        get {
            string size = Size >= 1 << 20 ? (Size / 1048576.0).ToString("0.0", CultureInfo.CurrentCulture) + " MB" : Math.Max(1, Size / 1024).ToString(CultureInfo.CurrentCulture) + " KB";
            return FileName + "  ·  " + size + "  ·  " + Modified.ToString("d MMM yyyy", CultureInfo.CurrentCulture);
        }
    }

    string id, wname, newest, state, stateText, checkedOn; object stateBrush;
    public string WingetId { get { return id ?? ""; } set { id = value; Raise("WingetId"); Raise("Match"); } }
    public string WingetName { get { return wname ?? ""; } set { wname = value; Raise("WingetName"); Raise("Match"); Raise("Title"); } }
    public string Match { get { return string.IsNullOrEmpty(id) ? "" : (WingetName + " (" + id + ")"); } }
    public string Newest { get { return newest ?? ""; } set { newest = value; Raise("Newest"); } }
    /// <summary>Old, Current, NotFound, NoVersion, Skipped, Checking, or "" (not checked yet).</summary>
    public string State { get { return state ?? ""; } set { state = value; Raise("State"); } }
    public string StateText { get { return stateText ?? ""; } set { stateText = value; Raise("StateText"); } }
    public object StateBrush { get { return stateBrush; } set { stateBrush = value; Raise("StateBrush"); } }
    public string CheckedOn { get { return checkedOn ?? ""; } set { checkedOn = value; Raise("CheckedOn"); } }
}

/// <summary>A file kept with an installer (a licence-code zip, say): whether to rename it, and to what.</summary>
public class Companion : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    void Raise(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
    bool use; string newName;
    public bool Use { get { return use; } set { use = value; Raise("Use"); } }
    public string Path { get; set; }
    public string Name { get { return System.IO.Path.GetFileName(Path); } }
    public string NewName { get { return newName ?? ""; } set { newName = value; Raise("NewName"); } }
    public string[] Inside { get; set; }
    public string InsideText { get { return Inside != null && Inside.Length > 0 ? "and inside it: " + string.Join(", ", Inside) : ""; } }
    public string OldVer { get; set; }
    public string NewVer { get; set; }
}
}
'@
}
#endregion CORE

#region INSTALLERS
# ---------------------------------------------------------------------------
#  Reading the installers: program name and version from the file name or its details
# ---------------------------------------------------------------------------
$script:Items = New-Object 'System.Collections.ObjectModel.ObservableCollection[IvcCore.Installer]'
$script:MatchPath = Join-Path $script:DataDir 'matches.json'
$script:WingetMatches = @{}   # program (lower case) -> @{ Id; Name; Skip; Newest; Checked }
$script:Extensions = '.exe', '.msi', '.msix', '.msixbundle'

function Read-Matches {
    $script:WingetMatches = @{}
    if (-not (Test-Path -LiteralPath $script:MatchPath)) { return }
    try {
        foreach ($m in @(Get-Content -LiteralPath $script:MatchPath -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })) {
            if ($m.Key) { $script:WingetMatches[$m.Key] = $m }
        }
    } catch { Write-AppLog "matches.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Matches {
    try { ConvertTo-Json -InputObject @($script:WingetMatches.Values) -Depth 3 | Set-Content -LiteralPath $script:MatchPath -Encoding UTF8 }
    catch { Write-AppLog "matches.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-Key([string]$Product) { return ($Product.ToLowerInvariant() -replace '[^a-z0-9+]', '') }

function Get-InstallerInfo([IO.FileInfo]$File) {
    <# The program and version: the version from the name when it has one, else from the file's details. #>
    $base = [IO.Path]::GetFileNameWithoutExtension($File.Name)
    $vi = $null; try { $vi = $File.VersionInfo } catch { $vi = $null }
    # A version in the name: 8.5.0, v2.40.0, 3.0.18 (not 64 from x64, nor a year on its own).
    $nameVer = ''; $before = $base
    $m = [regex]::Match($base, '(?i)(?<![\d.])v?(\d+(?:[._]\d+){1,3})(?![\d])')
    if ($m.Success) { $nameVer = $m.Groups[1].Value.Replace('_', '.'); $before = $base.Substring(0, $m.Index) }
    $fromName = $before -creplace '(?<=[a-z])(?=[A-Z][a-z])', ' ' -replace '[_\-\.]+', ' '
    $fromName = $fromName -replace '(?i)\b(setup|installer|install|x64|x86|win64|win32|amd64|arm64|64 ?bit|32 ?bit|windows|win|full|offline|portable|latest|release)\b', ' '
    $fromName = ($fromName -replace '\s+', ' ').Trim(' ', '-', '(', ')')
    $product = ''
    if ($vi -and $vi.ProductName -and $vi.ProductName.Trim() -notmatch '(?i)^(setup|installer|install|inno setup|nsis|windows installer)') { $product = $vi.ProductName.Trim() }
    if (-not $product) { $product = $fromName }
    if (-not $product) { $product = $base }
    $version = ''; $from = ''
    if ($nameVer) { $version = $nameVer; $from = 'its name' }
    elseif ($vi -and $vi.ProductVersion -and $vi.ProductVersion -match '\d+\.\d+') { $version = ($vi.ProductVersion -replace ',\s*', '.' -replace '\s.*$', ''); $from = 'the file''s details' }
    elseif ($vi -and $vi.FileVersion -and $vi.FileVersion -match '\d+\.\d+') { $version = ($vi.FileVersion -replace ',\s*', '.' -replace '\s.*$', ''); $from = 'the file''s details' }
    return [pscustomobject]@{ Product = $product; Version = $version; From = $from }
}

function Compare-Version([string]$A, [string]$B) {
    <# -1, 0 or 1: version A against version B, number by number (8.9.10 is newer than 8.9.9). #>
    $pa = @($A -split '[^0-9A-Za-z]+' | Where-Object { $_ }); $pb = @($B -split '[^0-9A-Za-z]+' | Where-Object { $_ })
    for ($i = 0; $i -lt [Math]::Max($pa.Count, $pb.Count); $i++) {
        $x = if ($i -lt $pa.Count) { $pa[$i] } else { '0' }; $y = if ($i -lt $pb.Count) { $pb[$i] } else { '0' }
        $nx = 0L; $ny = 0L
        if ([long]::TryParse($x, [ref]$nx) -and [long]::TryParse($y, [ref]$ny)) { if ($nx -ne $ny) { return [Math]::Sign($nx - $ny) } }
        else { $c = [string]::Compare($x, $y, $true); if ($c) { return [Math]::Sign($c) } }
    }
    return 0
}

function Get-Folders { return @($script:Settings.Folders | Where-Object { $_ }) }

function Read-Installers([scriptblock]$Then) {
    <# Reads the folders in the background (a big folder or a NAS can take a while), with a progress panel;
       $Then runs once the list is ready. #>
    $ui = $script:UI
    Show-Folders
    if ($script:ReadJob) { return }
    $folders = @(Get-Folders)
    $sync = [hashtable]::Synchronized(@{ Found = 0; Current = ''; Stop = $false })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript("function Get-InstallerInfo { ${function:Get-InstallerInfo} }").AddScript({
        param($Folders, $Exts, $Sync)
        foreach ($f in $Folders) {
            if (-not (Test-Path -LiteralPath $f)) { continue }
            $Sync.Current = $f
            foreach ($file in (Get-ChildItem -LiteralPath $f -Recurse -File -ErrorAction SilentlyContinue)) {
                if ($Sync.Stop) { return }
                if ($Exts -notcontains $file.Extension.ToLowerInvariant()) { continue }
                $Sync.Current = $file.Name
                $info = Get-InstallerInfo $file
                $Sync.Found++
                [pscustomobject]@{ Path = $file.FullName; Size = $file.Length; Modified = $file.LastWriteTime; Product = $info.Product; Version = $info.Version; From = $info.From }
            }
        }
    }).AddArgument($folders).AddArgument([string[]]$script:Extensions).AddArgument($sync)
    $script:ReadJob = @{ PS = $ps; Async = $ps.BeginInvoke(); Sync = $sync; Then = $Then }
    if (-not $script:CheckJob -and -not $script:DownloadJob) {
        $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $true
        $ui.WorkLabel.Text = "Reading $($folders.Count) folder$(if ($folders.Count -ne 1) { 's' })..."
    }
    $ui.BtnCheck.IsEnabled = $false; $ui.BtnRescan.IsEnabled = $false
    Set-Status 'Reading the folders: looking for installers and their versions...'
    $script:ReadTimer.Start()
}

function Update-Read {
    $j = $script:ReadJob
    if (-not $j) { return }
    $ui = $script:UI
    if (-not $j.Async.IsCompleted) {
        $ui.WorkLabel.Text = "Reading the folders: $($j.Sync.Found) installer$(if ($j.Sync.Found -ne 1) { 's' }) found  ·  $($j.Sync.Current)"
        return
    }
    $script:ReadTimer.Stop()
    $script:ReadJob = $null
    $found = @()
    try { $found = @($j.PS.EndInvoke($j.Async)) } catch { Write-AppLog "Reading folders: $($_.Exception.Message)" } finally { $j.PS.Dispose() }
    $ui.WorkPanel.Visibility = 'Collapsed'; $ui.WorkBar.IsIndeterminate = $false
    $ui.BtnCheck.IsEnabled = $true; $ui.BtnRescan.IsEnabled = $true
    $keep = $ui.LstItems.SelectedItem
    $script:Items.Clear()
    foreach ($f in $found) {
        if (-not $f.Path) { continue }
        $it = New-Object IvcCore.Installer
        $it.Path = $f.Path; $it.Size = $f.Size; $it.Modified = $f.Modified
        $it.Product = $f.Product; $it.Version = $f.Version; $it.VersionFrom = $f.From
        Set-FromMatch $it
        $script:Items.Add($it)
    }
    Show-Items
    if ($keep) { $again = @($script:Items | Where-Object { $_.Path -eq $keep.Path })[0]; if ($again) { $ui.LstItems.SelectedItem = $again } }
    Set-Status "Found $($script:Items.Count) installer$(if ($script:Items.Count -ne 1) { 's' })."
    if ($j.Then) { & $j.Then }
}

function Set-FromMatch([IvcCore.Installer]$It) {
    <# The last answer from winget for this program, compared with this installer's version. #>
    $m = $script:WingetMatches[(Get-Key $It.Product)]
    $It.WingetId = ''; $It.WingetName = ''; $It.Newest = ''; $It.CheckedOn = ''
    if ($m) { $It.WingetId = $m.Id; $It.WingetName = $m.Name; $It.Newest = $m.Newest; $It.CheckedOn = $m.Checked }
    if ($m -and $m.Skip) { Set-State $It 'Skipped' 'Not on winget (you said so)' 'Soft'; return }
    if (-not $It.Version) { Set-State $It 'NoVersion' 'No version in its name' 'Soft'; return }
    if (-not $m) { Set-State $It '' 'Not checked yet' 'Soft'; return }
    if (-not $m.Id) { Set-State $It 'NotFound' 'Not found on winget' 'Soft'; return }
    if (-not $m.Newest) { Set-State $It '' 'Not checked yet' 'Soft'; return }
    switch (Compare-Version $It.Version $m.Newest) {
        -1 { Set-State $It 'Old' "Out of date: $($m.Newest) is out" 'Warn' }
        0 { Set-State $It 'Current' 'Up to date' 'Good' }
        default { Set-State $It 'Current' "Up to date (winget has $($m.Newest))" 'Good' }
    }
}

function Set-State([IvcCore.Installer]$It, [string]$State, [string]$Text, [string]$Tone) {
    $It.State = $State; $It.StateText = $Text; $It.StateBrush = Get-Brush $Tone
}

function Show-Folders {
    $ui = $script:UI
    $items = @(Get-Folders | ForEach-Object {
        $there = Test-Path -LiteralPath $_
        [pscustomobject]@{ Path = $_; Name = $(if (Split-Path -Leaf $_) { Split-Path -Leaf $_ } else { $_ }); Info = $(if ($there) { $_ } else { "Not found: $_" }); InfoBrush = (Get-Brush $(if ($there) { 'Soft' } else { 'Warn' })) } })
    $ui.LstFolders.ItemsSource = $items
    $ui.TxtNoFolders.Visibility = if ($items.Count) { 'Collapsed' } else { 'Visible' }
    $ui.BtnRemoveFolder.IsEnabled = [bool]$ui.LstFolders.SelectedItem
}

function Add-Folder {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Choose a folder of installers. Folders inside it are looked through too.'
    if ($dlg.ShowDialog() -ne 'OK') { return }
    $f = $dlg.SelectedPath.TrimEnd('\'); if ($f.Length -eq 2) { $f += '\' }
    if (@(Get-Folders) -contains $f) { Set-Status 'That folder is on the list already.'; return }
    $script:Settings.Folders = @(Get-Folders) + $f
    Save-AppSetting
    Read-Installers { if (@($script:Items | Where-Object { $_.Version -and -not $_.CheckedOn }).Count) { Start-Check } }
}

function Remove-Folder {
    $sel = $script:UI.LstFolders.SelectedItem
    if (-not $sel) { return }
    if (-not (Show-AppMessage "Take $($sel.Path) off the list? The files in it aren't touched." 'Remove folder' 'Remove folder' 'Cancel')) { return }
    $script:Settings.Folders = @(Get-Folders | Where-Object { $_ -ne $sel.Path })
    Save-AppSetting
    Read-Installers
}

function Show-Items {
    $ui = $script:UI
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
    $view.SortDescriptions.Clear()
    $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription 'Product', 'Ascending'))
    $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription 'Version', 'Descending'))
    $view.Refresh()
    $all = @($script:Items)
    $old = @($all | Where-Object { $_.State -eq 'Old' }).Count
    $cur = @($all | Where-Object { $_.State -eq 'Current' }).Count
    $nf = @($all | Where-Object { $_.State -in 'NotFound', 'NoVersion', 'Skipped' }).Count
    $parts = @("$($all.Count) installer$(if ($all.Count -ne 1) { 's' })")
    if ($old) { $parts += "$old out of date" }
    if ($cur) { $parts += "$cur up to date" }
    if ($nf) { $parts += "$nf not checked against winget" }
    $last = @($all | Where-Object { $_.CheckedOn } | Sort-Object CheckedOn -Descending)[0]
    if ($last) { $parts += "checked $([datetime]::Parse($last.CheckedOn, [Globalization.CultureInfo]::InvariantCulture).ToString('d MMM, HH:mm'))" }
    $ui.TxtSummary.Text = $parts -join '  ·  '
    $ui.TxtSummary.Foreground = Get-Brush $(if ($old) { 'Warn' } else { 'Soft' })
    $ui.TxtNoItems.Visibility = if ($all.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtNoItems.Text = if (Get-Folders) { 'No installers (.exe, .msi, .msix) in these folders.' } else { 'No folders yet. Add folder... picks a folder of installers.' }
    Show-Detail
}
#endregion INSTALLERS

#region WINGET
# ---------------------------------------------------------------------------
#  Asking winget: searching, the newest version, downloading
# ---------------------------------------------------------------------------
$script:WingetScript = {
    # Runs winget and reads its table of results. (Used in the background, so it's self-contained.)
    function Invoke-Winget([string[]]$WArgs) {
        [Console]::OutputEncoding = [Text.Encoding]::UTF8
        $out = & winget.exe @WArgs --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object { "$_" }
        return @($out)
    }
    function Read-Table([string[]]$Lines) {
        $rows = @()
        $h = -1
        for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match '^\s*Name\s+Id\s+Version' -and $i + 1 -lt $Lines.Count -and $Lines[$i + 1] -match '^-{10,}') { $h = $i; break } }
        if ($h -lt 0) { return $rows }
        $head = $Lines[$h] -replace '^.*?(?=Name\s)', ''
        $offset = $Lines[$h].Length - $head.Length
        $cId = $head.IndexOf('Id'); $cVer = $head.IndexOf('Version'); $cMatch = $head.IndexOf('Match'); $cSrc = $head.IndexOf('Source')
        $cEnd = if ($cMatch -gt 0) { $cMatch } elseif ($cSrc -gt 0) { $cSrc } else { -1 }
        for ($i = $h + 2; $i -lt $Lines.Count; $i++) {
            $l = $Lines[$i]
            if ($l.Length -le $offset + $cVer) { continue }
            $l = $l.Substring($offset)
            $name = $l.Substring(0, [Math]::Min($cId, $l.Length)).Trim()
            $id = $l.Substring($cId, $cVer - $cId).Trim()
            $ver = if ($cEnd -gt 0 -and $l.Length -gt $cVer) { $l.Substring($cVer, [Math]::Min($cEnd, $l.Length) - $cVer).Trim() } else { $l.Substring($cVer).Trim() }
            if ($id -and $id -notmatch '\s') { $rows += [pscustomobject]@{ Name = $name.TrimEnd([char]0x2026); Id = $id; Version = ($ver -split '\s+')[0] } }
        }
        return $rows
    }
    function Find-Best($Rows, [string]$Product) {
        $want = ($Product.ToLowerInvariant() -replace '[^a-z0-9+]', '')
        if (-not $want) { return $null }
        $score = { param($r)
            $n = ($r.Name.ToLowerInvariant() -replace '[^a-z0-9+]', ''); $i = ($r.Id.ToLowerInvariant() -replace '[^a-z0-9+]', '')
            if ($n -eq $want) { 100 } elseif ($i.EndsWith($want)) { 90 } elseif ($n.StartsWith($want)) { 70 } elseif ($want.StartsWith($n) -and $n.Length -ge 4) { 60 } elseif ($i.Contains($want)) { 50 } else { 0 } }
        $best = $null; $top = 0
        foreach ($r in $Rows) { $s = & $score $r; if ($s -gt $top) { $top = $s; $best = $r } }
        return $best
    }
}

function Start-Check([IvcCore.Installer[]]$Only) {
    <# Looks each program up on winget, four at a time, in the background. #>
    if ($script:CheckJob) { return }
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        [void](Show-AppMessage "winget wasn't found on this PC. It comes with Windows 10 and 11 as App Installer: get it from the Microsoft Store, then try again.")
        Start-Process 'ms-windows-store://pdp/?productid=9NBLGGH4NNS1'
        return
    }
    $list = if ($Only) { @($Only) } else { @($script:Items | Where-Object { $_.Version }) }
    # One look-up per program (several installers of the same program share it).
    $jobs = @{}
    foreach ($it in $list) {
        $key = Get-Key $it.Product
        $m = $script:WingetMatches[$key]
        if ($m -and $m.Skip) { continue }
        if (-not $jobs.ContainsKey($key)) { $jobs[$key] = [pscustomobject]@{ Key = $key; Product = $it.Product; Id = $(if ($m) { $m.Id } else { '' }) } }
        Set-State $it 'Checking' 'Checking...' 'Soft'
    }
    if (-not $jobs.Count) { Set-Status 'Nothing to check.'; return }
    $pool = [RunspaceFactory]::CreateRunspacePool(1, 4); $pool.Open()
    $runs = @()
    foreach ($j in $jobs.Values) {
        $ps = [PowerShell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript($script:WingetScript.ToString()).AddScript({
            param($Job)
            if ($Job.Id) {
                $rows = Read-Table (Invoke-Winget @('search', '--id', $Job.Id, '--exact', '--source', 'winget'))
                $r = @($rows | Where-Object { $_.Id -eq $Job.Id })[0]
            } else {
                $rows = Read-Table (Invoke-Winget @('search', $Job.Product, '--source', 'winget'))
                $r = Find-Best $rows $Job.Product
                # Nothing? Try again with the words run together (Power Toys -> PowerToys) or the first word only.
                foreach ($try in @(($Job.Product -replace '\s+', ''), ($Job.Product -split '\s+')[0]) | Select-Object -Unique) {
                    if ($r -or -not $try -or $try -eq $Job.Product -or $try.Length -lt 3) { continue }
                    $r = Find-Best (Read-Table (Invoke-Winget @('search', $try, '--source', 'winget'))) $Job.Product
                }
            }
            [pscustomobject]@{ Key = $Job.Key; Id = $(if ($r) { $r.Id } else { '' }); Name = $(if ($r) { $r.Name } else { '' }); Newest = $(if ($r) { $r.Version } else { '' }) }
        }).AddArgument($j)
        $runs += @{ PS = $ps; Async = $ps.BeginInvoke(); Done = $false }
    }
    $script:CheckJob = @{ Pool = $pool; Runs = $runs; Total = $runs.Count; Stopped = $false }
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $false; $ui.WorkBar.Maximum = $runs.Count; $ui.WorkBar.Value = 0
    $ui.WorkLabel.Text = "Looking up $($runs.Count) program$(if ($runs.Count -ne 1) { 's' }) on winget..."
    $ui.BtnCheck.IsEnabled = $false
    $script:CheckTimer.Start()
}

function Update-Check {
    $j = $script:CheckJob
    if (-not $j) { return }
    $ui = $script:UI
    $now = (Get-Date).ToString('s')
    foreach ($r in $j.Runs) {
        if ($r.Done -or -not $r.Async.IsCompleted) { continue }
        $r.Done = $true
        try {
            $res = @($r.PS.EndInvoke($r.Async))[0]
            if ($res) {
                $old = $script:WingetMatches[$res.Key]
                $script:WingetMatches[$res.Key] = [pscustomobject]@{ Key = $res.Key; Id = $res.Id; Name = $res.Name; Newest = $res.Newest; Skip = $false; Checked = $now; Chosen = [bool]($old -and $old.Chosen) }
                foreach ($it in @($script:Items | Where-Object { (Get-Key $_.Product) -eq $res.Key })) { Set-FromMatch $it }
            }
        } catch { Write-AppLog "winget: $($_.Exception.Message)" } finally { $r.PS.Dispose() }
    }
    $done = @($j.Runs | Where-Object { $_.Done }).Count
    $ui.WorkBar.Value = $done
    $ui.WorkLabel.Text = "Looking up on winget: $done of $($j.Total) done"
    if ($done -lt $j.Total -and -not $j.Stopped) { return }
    $script:CheckTimer.Stop()
    $script:CheckJob = $null
    foreach ($r in $j.Runs) { if (-not $r.Done) { try { $r.PS.Stop(); $r.PS.Dispose() } catch { Write-Verbose 'stopped' } } }
    $j.Pool.Close(); $j.Pool.Dispose()
    foreach ($it in @($script:Items | Where-Object { $_.State -eq 'Checking' })) { Set-FromMatch $it }
    $ui.WorkPanel.Visibility = 'Collapsed'; $ui.BtnCheck.IsEnabled = $true
    Save-Matches
    Show-Items
    $old = @($script:Items | Where-Object { $_.State -eq 'Old' }).Count
    Write-AppLog "Checked $done program(s) on winget; $old out of date"
    Set-Status $(if ($j.Stopped) { "Stopped after $done of $($j.Total)." } elseif ($old) { "$old installer$(if ($old -ne 1) { 's are' } else { ' is' }) out of date. Pick one and press Download newest." } else { 'Checked: nothing is out of date.' }) $(if ($old) { 'Warn' } else { 'Good' })
}

function Show-MatchDialog {
    <# Search winget by hand and pick the right program, or say it isn't on winget. #>
    $it = $script:UI.LstItems.SelectedItem
    if (-not $it) { return }
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" Height="540" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="22,18,22,16">
    <TextBlock x:Name="MHead" DockPanel.Dock="Top" Style="{StaticResource Head}" FontSize="17" TextWrapping="Wrap"/>
    <TextBlock DockPanel.Dock="Top" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,6,0,10" Text="Search winget for the program, then pick it. Your choice is remembered for this program."/>
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
      <Button x:Name="MSearch" DockPanel.Dock="Right" Content="Search" Style="{StaticResource Accent}" Margin="8,0,0,0" IsDefault="True"/>
      <TextBox x:Name="MText" Height="34"/>
    </DockPanel>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
      <Button x:Name="MSkip" Content="Not on winget" Margin="0,0,24,0" ToolTip="Don't look this program up again"/>
      <Button x:Name="MUse" Content="Use this one" Style="{StaticResource Accent}" MinWidth="110" IsEnabled="False"/>
      <Button x:Name="MCancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
    <TextBlock x:Name="MInfo" DockPanel.Dock="Bottom" Foreground="{Soft}" Margin="2,8,0,0"/>
    <Border BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
      <ListBox x:Name="MList" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
        <ListBox.ItemTemplate><DataTemplate>
          <DockPanel>
            <TextBlock DockPanel.Dock="Right" Text="{Binding Version}" Foreground="{Soft}" Margin="12,0,0,0"/>
            <StackPanel>
              <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <TextBlock Text="{Binding Id}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
          </DockPanel>
        </DataTemplate></ListBox.ItemTemplate>
      </ListBox>
    </Border>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = 'Change match'
    $w.FindName('MHead').Text = "Which program is $($it.FileName)?"
    $box = $w.FindName('MText'); $list = $w.FindName('MList'); $info = $w.FindName('MInfo'); $use = $w.FindName('MUse')
    $box.Text = $it.Product
    $script:MatchChoice = $null
    $search = {
        $w.Cursor = [Windows.Input.Cursors]::Wait; $info.Text = 'Searching winget...'
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, 'Background')
        try {
            . ([scriptblock]::Create($script:WingetScript.ToString()))
            $rows = @(Read-Table (Invoke-Winget @('search', $box.Text.Trim(), '--source', 'winget')))
            $list.ItemsSource = $rows
            $info.Text = if ($rows.Count) { "$($rows.Count) found. Pick the right one." } else { 'Nothing found. Try fewer or other words.' }
        } finally { $w.Cursor = $null }
    }
    $w.FindName('MSearch').Add_Click($search)
    $list.Add_SelectionChanged({ $use.IsEnabled = [bool]$list.SelectedItem })
    $use.Add_Click({ $script:MatchChoice = $list.SelectedItem; $w.Close() })
    $list.Add_MouseDoubleClick({ if ($list.SelectedItem) { $script:MatchChoice = $list.SelectedItem; $w.Close() } })
    $w.FindName('MSkip').Add_Click({ $script:MatchChoice = 'skip'; $w.Close() })
    $w.FindName('MCancel').Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ & $search })
    [void]$w.ShowDialog()
    if (-not $script:MatchChoice) { return }
    $key = Get-Key $it.Product
    if ($script:MatchChoice -eq 'skip') {
        $script:WingetMatches[$key] = [pscustomobject]@{ Key = $key; Id = ''; Name = ''; Newest = ''; Skip = $true; Checked = (Get-Date).ToString('s'); Chosen = $true }
    } else {
        $c = $script:MatchChoice
        $script:WingetMatches[$key] = [pscustomobject]@{ Key = $key; Id = $c.Id; Name = $c.Name; Newest = $c.Version; Skip = $false; Checked = (Get-Date).ToString('s'); Chosen = $true }
    }
    Save-Matches
    foreach ($i in @($script:Items | Where-Object { (Get-Key $_.Product) -eq $key })) { Set-FromMatch $i }
    Show-Items
    Set-Status $(if ($script:MatchChoice -eq 'skip') { "$($it.Product) won't be looked up on winget again." } else { "$($it.Product) is now matched with $($script:MatchChoice.Name)." }) 'Good'
}

function Start-Download {
    <# winget saves the newest installer in the same folder as the old one (in the background). #>
    $it = $script:UI.LstItems.SelectedItem
    if (-not $it -or -not $it.WingetId -or $script:DownloadJob) { return }
    $dir = $it.Folder
    $before = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript($script:WingetScript.ToString()).AddScript({
        param($Id, $Dir)
        Invoke-Winget @('download', '--id', $Id, '--exact', '--source', 'winget', '--download-directory', $Dir, '--accept-package-agreements')
    }).AddArgument($it.WingetId).AddArgument($dir)
    $script:DownloadJob = @{ PS = $ps; Async = $ps.BeginInvoke(); Item = $it; Dir = $dir; Before = $before }
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $true
    $ui.WorkLabel.Text = "Downloading the newest $($it.WingetName) ($($it.Newest)) into $dir..."
    $ui.BtnDownload.IsEnabled = $false; $ui.BtnStopWork.Visibility = 'Collapsed'
    $script:DownloadTimer.Start()
}

function Update-Download {
    $j = $script:DownloadJob
    if (-not $j -or -not $j.Async.IsCompleted) { return }
    $script:DownloadTimer.Stop()
    $script:DownloadJob = $null
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Collapsed'; $ui.WorkBar.IsIndeterminate = $false; $ui.BtnStopWork.Visibility = 'Visible'
    $out = @()
    try { $out = @($j.PS.EndInvoke($j.Async)) } catch { $out = @($_.Exception.Message) } finally { $j.PS.Dispose() }
    # winget leaves a .yaml description beside the installer: not needed here.
    $new = @(Get-ChildItem -LiteralPath $j.Dir -File -ErrorAction SilentlyContinue | Where-Object { $j.Before -notcontains $_.FullName })
    foreach ($y in @($new | Where-Object { $_.Extension -eq '.yaml' })) { Remove-Item -LiteralPath $y.FullName -Force -ErrorAction SilentlyContinue }
    $got = @($new | Where-Object { $_.Extension -ne '.yaml' })
    if (-not $got.Count) {
        $why = (@($out | Where-Object { $_ -and $_ -notmatch '^\s*[-\\|/]\s*$' -and $_ -notmatch '[█▒]' }) | Select-Object -Last 4) -join "`n"
        Write-AppLog "Download failed for $($j.Item.WingetId): $why"
        [void](Show-AppMessage "The newest installer wasn't downloaded.`n`n$why")
        Set-Status 'Not downloaded.' 'Bad'
        return
    }
    Write-AppLog "Downloaded $($got.Name -join ', ') for $($j.Item.WingetId)"
    $old = $j.Item
    $companions = Get-Companions $old $j.Item.Newest
    $answer = Show-SaveAs $old $got[0] (Get-NewName $old $got[0] $j.Item.Newest) $j.Item.Newest $companions
    $newName = $answer.Name
    if ($answer.Companions) { Rename-Companions $companions }
    if ($answer.Recycle) {
        try { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($old.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') } catch { Write-AppLog "Couldn't recycle $($old.Path): $($_.Exception.Message)" }
    }
    # Named the way you name them: the old name with the new version in it (or as you changed it).
    $target = Join-Path $j.Dir $newName
    if ((Test-Path -LiteralPath $target) -and $target -ne $got[0].FullName) {
        $stem = [IO.Path]::GetFileNameWithoutExtension($newName); $ext = [IO.Path]::GetExtension($newName); $n = 2
        while (Test-Path -LiteralPath (Join-Path $j.Dir "$stem ($n)$ext")) { $n++ }
        $target = Join-Path $j.Dir "$stem ($n)$ext"
    }
    if ($target -ne $got[0].FullName) {
        try { Move-Item -LiteralPath $got[0].FullName -Destination $target -ErrorAction Stop; Write-AppLog "Renamed $($got[0].Name) to $(Split-Path -Leaf $target)"; $got = @(Get-Item -LiteralPath $target) + @($got | Select-Object -Skip 1) }
        catch { Write-AppLog "Couldn't rename $($got[0].Name): $($_.Exception.Message)" }
    }
    # The new file's version comes from winget, so it's matched straight away (once the folders are read again).
    $script:AfterDownload = @{ Got = @($got | ForEach-Object { $_.FullName }); OldKey = (Get-Key $old.Product); Name = $got[0].Name }
    Read-Installers {
        $a = $script:AfterDownload; $script:AfterDownload = $null
        $n = @($script:Items | Where-Object { $a.Got -contains $_.Path })[0]
        if ($n) {
            $key = Get-Key $n.Product
            if (-not $script:WingetMatches[$key] -or -not $script:WingetMatches[$key].Id) { $script:WingetMatches[$key] = $script:WingetMatches[$a.OldKey]; Save-Matches; Set-FromMatch $n }
            $script:UI.LstItems.SelectedItem = $n
        }
        Show-Items
        Set-Status "Downloaded $($a.Name)." 'Good'
    }
}

function Show-SaveAs([IvcCore.Installer]$Old, [IO.FileInfo]$New, [string]$Suggested, [string]$Version, $Companions) {
    <# After a download: the new installer's name (worked out from the old one, and yours to change) and whether
       the old one goes to the Recycle Bin. #>
    $x = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="600" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="SHead" Style="{StaticResource Head}" FontSize="17" TextWrapping="Wrap"/>
    <TextBlock Text="Your old installer" Style="{StaticResource Label}"/>
    <TextBlock x:Name="SOld" FontFamily="Consolas" TextWrapping="Wrap"/>
    <TextBlock Text="Save the new one as (named like the old one: change it if you like)" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="SReset" DockPanel.Dock="Right" Content="As winget named it" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center"/>
      <TextBox x:Name="SName" Height="34" FontFamily="Consolas"/>
    </DockPanel>
    <TextBlock x:Name="SErr" Foreground="{Bad}" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <CheckBox x:Name="SRecycle" Content="Send the old installer to the Recycle Bin" IsChecked="True" Margin="0,12,0,0"/>
    <DockPanel Margin="0,16,0,4">
      <Button x:Name="SAddComp" DockPanel.Dock="Right" Content="Add a file..." Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Another file kept with it (a licence code, say) to rename too"/>
      <TextBlock Text="Files kept with it (licence codes and so on): ticked ones are renamed too. Change any new name if you like." Foreground="{Soft}" TextWrapping="Wrap" VerticalAlignment="Center"/>
    </DockPanel>
    <TextBlock x:Name="SNoComp" Text="None found beside it. Add a file... picks one." Foreground="{Soft}" FontSize="12.5" Margin="2,4,0,0"/>
    <ItemsControl x:Name="SCompList">
      <ItemsControl.ItemTemplate><DataTemplate>
        <DockPanel Margin="0,6,0,0">
          <CheckBox DockPanel.Dock="Left" IsChecked="{Binding Use, Mode=TwoWay}" VerticalAlignment="Top" Margin="0,8,10,0"/>
          <StackPanel>
            <TextBlock Text="{Binding Name}" FontFamily="Consolas" FontSize="12.5" Foreground="{Soft}" TextWrapping="Wrap"/>
            <TextBox Text="{Binding NewName, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Height="30" FontFamily="Consolas" FontSize="12.5" Margin="0,3,0,0"/>
            <TextBlock Text="{Binding InsideText}" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="2,2,0,0"/>
          </StackPanel>
        </DockPanel>
      </DataTemplate></ItemsControl.ItemTemplate>
    </ItemsControl>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="SOk" Content="Save" Style="{StaticResource Accent}" MinWidth="96" IsDefault="True" Margin="0"/>
    </StackPanel>
  </StackPanel>
</Window>
"@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = 'Download newest'
    $w.FindName('SHead').Text = "Downloaded $($Old.WingetName) $Version"
    $w.FindName('SOld').Text = $Old.FileName
    $box = $w.FindName('SName'); $err = $w.FindName('SErr'); $rec = $w.FindName('SRecycle')
    $box.Text = $Suggested
    $compList = $w.FindName('SCompList'); $noComp = $w.FindName('SNoComp')
    $compList.ItemsSource = $Companions
    $noComp.Visibility = if ($Companions.Count) { 'Collapsed' } else { 'Visible' }
    $script:SaveAsVer = Get-VersionText $Old $Version
    $w.FindName('SAddComp').Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = 'Another file to rename with the installer'; $dlg.InitialDirectory = $Old.Folder; $dlg.Multiselect = $true
        if (-not $dlg.ShowDialog($w)) { return }
        $ov = if ($script:SaveAsVer) { $script:SaveAsVer.Old } else { $Old.Version }
        $nv = if ($script:SaveAsVer) { $script:SaveAsVer.New } else { $Version }
        foreach ($f in $dlg.FileNames) {
            if (@($Companions | Where-Object { $_.Path -eq $f }).Count -or $f -eq $Old.Path) { continue }
            $c = New-Companion $f $ov $nv; $c.Use = $true; $Companions.Add($c)
        }
        $noComp.Visibility = if ($Companions.Count) { 'Collapsed' } else { 'Visible' }
    })
    # One button that swaps between winget's name and your way of naming it (so the swap can be undone).
    $script:SaveAsLike = $Suggested
    $w.FindName('SReset').Add_Click({
        $b = $w.FindName('SReset')
        if ($b.Content -eq 'As winget named it') { $script:SaveAsLike = $box.Text; $box.Text = $New.Name; $b.Content = 'Back to my naming' }
        else { $box.Text = $script:SaveAsLike; $b.Content = 'As winget named it' }
    })
    $script:SaveAsAnswer = [pscustomobject]@{ Name = $Suggested; Recycle = $false; Companions = $false }
    $w.FindName('SOk').Add_Click({
        $n = $box.Text.Trim()
        if (-not $n) { $err.Text = 'Type a name.'; return }
        if ($n.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { $err.Text = 'A file name can''t have \ / : * ? " < > | in it.'; return }
        if ([IO.Path]::GetExtension($n) -ne $New.Extension) { $n += $New.Extension }
        foreach ($c in @($Companions | Where-Object { $_.Use })) {
            $cn = $c.NewName.Trim()
            if (-not $cn -or $cn.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { $err.Text = "The new name for $($c.Name) isn't a file name."; return }
            $c.NewName = $cn
        }
        $script:SaveAsAnswer = [pscustomobject]@{ Name = $n; Recycle = [bool]$rec.IsChecked; Companions = [bool]@($Companions | Where-Object { $_.Use }).Count }
        $w.Close()
    })
    $w.Add_ContentRendered({ $box.Focus() | Out-Null; $box.Select(0, [IO.Path]::GetFileNameWithoutExtension($box.Text).Length) })
    [void]$w.ShowDialog()
    return $script:SaveAsAnswer
}

function Get-VersionText([IvcCore.Installer]$Old, [string]$Version) {
    <# The version as it's written in the old name ("5.2.4.32425") and the new one written the same way ("_" kept). #>
    if ($Old.VersionFrom -ne 'its name' -or -not $Old.Version) { return $null }
    $base = [IO.Path]::GetFileNameWithoutExtension($Old.FileName)
    $m = [regex]::Match($base, '(?i)(?<![\d.])v?(\d+(?:[._]\d+){1,3})(?![\d])')
    if (-not $m.Success) { return $null }
    $raw = $m.Groups[1].Value
    $sep = if ($raw.Contains('_')) { '_' } else { '.' }
    return [pscustomobject]@{ Old = $raw; New = $Version.Replace('.', $sep); Before = $base.Substring(0, $m.Groups[1].Index).Trim(' ', '-', '_', '.') }
}

function Get-Companions([IvcCore.Installer]$Old, [string]$Version) {
    <# Files kept beside the installer with the same program and version in their names, such as
       "Beyond Compare 5.2.4.32425 Code (Official).zip" next to "Beyond Compare 5.2.4.32425 x64.exe". #>
    $v = Get-VersionText $Old $Version
    $oldVer = if ($v) { $v.Old } else { $Old.Version }
    $newVer = if ($v) { $v.New } else { $Version }
    # The program's first word ("Beyond" from "Beyond Compare ..."), to spot its files when they're named differently.
    $word = @(([IO.Path]::GetFileNameWithoutExtension($Old.FileName) -split '[^A-Za-z0-9+]+') | Where-Object { $_.Length -ge 2 -and $_ -notmatch '^\d' })[0]
    $before = if ($v) { $v.Before } else { '' }
    $kinds = '.zip', '.txt', '.rar', '.7z', '.key', '.lic', '.reg', '.url', '.pdf', '.nfo', '.docx', '.rtf'
    $out = New-Object 'System.Collections.ObjectModel.ObservableCollection[IvcCore.Companion]'
    foreach ($f in @(Get-ChildItem -LiteralPath $Old.Folder -File -ErrorAction SilentlyContinue)) {
        if ($f.FullName -eq $Old.Path -or $kinds -notcontains $f.Extension.ToLowerInvariant()) { continue }
        $hasVer = $oldVer -and $f.Name.IndexOf($oldVer) -ge 0
        $sure = $hasVer -and $before -and $f.Name.StartsWith($before, [StringComparison]::OrdinalIgnoreCase)
        $maybe = $hasVer -or ($word -and $f.Name.StartsWith($word, [StringComparison]::OrdinalIgnoreCase))
        if (-not ($sure -or $maybe)) { continue }
        $c = New-Companion $f.FullName $oldVer $newVer
        $c.Use = $sure
        $out.Add($c)
    }
    return , $out
}

function New-Companion([string]$Path, [string]$OldVer, [string]$NewVer) {
    <# A row for the box: the new name has the new version in place of the old one (or is the same, for you to change). #>
    $c = New-Object IvcCore.Companion
    $c.Path = $Path; $c.OldVer = $OldVer; $c.NewVer = $NewVer
    $name = [IO.Path]::GetFileName($Path)
    $c.NewName = if ($OldVer -and $name.IndexOf($OldVer) -ge 0) { $name.Replace($OldVer, $NewVer) } else { $name }
    $inside = @()
    if ([IO.Path]::GetExtension($Path) -ieq '.zip') {
        # Only the names inside are looked at (never what the files say).
        try {
            $z = [IO.Compression.ZipFile]::OpenRead($Path)
            try { $inside = @($z.Entries | Where-Object { $_.Name -and (Test-InsideRename $_.Name $name $OldVer) } | ForEach-Object { $_.FullName }) } finally { $z.Dispose() }
        } catch { Write-AppLog "Couldn't look inside $($name): $($_.Exception.Message)" }
    }
    $c.Inside = [string[]]$inside
    return $c
}

function Test-InsideRename([string]$Entry, [string]$ZipName, [string]$OldVer) {
    <# A file inside a zip is renamed when it's named like the zip ("X Code (Official).txt" in "X Code (Official).zip")
       or has the old version in its name. #>
    return ([IO.Path]::GetFileNameWithoutExtension($Entry) -ieq [IO.Path]::GetFileNameWithoutExtension($ZipName)) -or ($OldVer -and $Entry.IndexOf($OldVer) -ge 0)
}

function Get-InsideName([string]$Entry, $C) {
    <# Named like the zip's new name when it was named like the zip; otherwise the old version swapped for the new. #>
    if ([IO.Path]::GetFileNameWithoutExtension($Entry) -ieq [IO.Path]::GetFileNameWithoutExtension($C.Name)) {
        return [IO.Path]::GetFileNameWithoutExtension($C.NewName) + [IO.Path]::GetExtension($Entry)
    }
    return $Entry.Replace($C.OldVer, $C.NewVer)
}

function Rename-Companions($Companions) {
    <# Renames each ticked file (and, in a zip, the files inside named like it or with the version), keeping what they hold. #>
    foreach ($c in @($Companions | Where-Object { $_.Use -and $_.NewName.Trim() })) {
        try {
            if ($c.Inside.Count) {
                $z = [IO.Compression.ZipFile]::Open($c.Path, 'Update')
                try {
                    foreach ($e in @($z.Entries | Where-Object { $_.Name -and (Test-InsideRename $_.Name $c.Name $c.OldVer) })) {
                        $n = $z.CreateEntry($e.FullName.Substring(0, $e.FullName.Length - $e.Name.Length) + (Get-InsideName $e.Name $c))
                        $n.LastWriteTime = $e.LastWriteTime
                        $src = $e.Open(); $dst = $n.Open()
                        try { $src.CopyTo($dst) } finally { $src.Dispose(); $dst.Dispose() }
                        $e.Delete()
                    }
                } finally { $z.Dispose() }
            }
            $target = Join-Path (Split-Path -Parent $c.Path) $c.NewName
            if ($target -ne $c.Path) {
                if (Test-Path -LiteralPath $target) { Write-AppLog "Not renamed (name taken): $($c.Name)"; continue }
                Move-Item -LiteralPath $c.Path -Destination $target -ErrorAction Stop
            }
            Write-AppLog "Renamed $($c.Name) to $($c.NewName)$(if ($c.Inside.Count) { ' (and inside it)' })"
        } catch {
            Write-AppLog "Couldn't rename $($c.Name): $($_.Exception.Message)"
            [void](Show-AppMessage "$($c.Name) couldn't be renamed:`n`n$($_.Exception.Message)")
        }
    }
}

function Get-NewName([IvcCore.Installer]$Old, [IO.FileInfo]$New, [string]$Version) {
    <# The old installer's name with the new version in place of the old one ("Notepad++ 8.5.0 Installer x64.exe" ->
       "Notepad++ 8.9.9.1 Installer x64.exe"), keeping the new file's own extension (it may be .msi now). When the old
       name had no version in it, the old name with the new version added at the end. #>
    $oldBase = [IO.Path]::GetFileNameWithoutExtension($Old.FileName)
    $ext = $New.Extension
    if ($Old.VersionFrom -eq 'its name' -and $Old.Version) {
        $m = [regex]::Match($oldBase, '(?i)(?<![\d.])v?(\d+(?:[._]\d+){1,3})(?![\d])')
        if ($m.Success) {
            $sep = if ($m.Groups[1].Value.Contains('_')) { '_' } else { '.' }
            $v = $Version.Replace('.', $sep)
            return $oldBase.Substring(0, $m.Groups[1].Index) + $v + $oldBase.Substring($m.Groups[1].Index + $m.Groups[1].Length) + $ext
        }
    }
    return "$oldBase $Version$ext"
}

function Open-Homepage {
    $it = $script:UI.LstItems.SelectedItem
    if (-not $it -or -not $it.WingetId) { return }
    $script:Window.Cursor = [Windows.Input.Cursors]::Wait
    try {
        . ([scriptblock]::Create($script:WingetScript.ToString()))
        $lines = Invoke-Winget @('show', '--id', $it.WingetId, '--exact', '--source', 'winget')
        $url = @($lines | ForEach-Object { if ($_ -match '^\s*(Homepage|Publisher Url):\s*(https?://\S+)') { $Matches[2] } })[0]
    } finally { $script:Window.Cursor = $null }
    if ($url) { Start-Process $url } else { Start-Process "https://winget.run/pkg/$($it.WingetId.Replace('.', '/'))" }
}
#endregion WINGET

#region DETAIL
function Show-Detail {
    $ui = $script:UI
    $it = $ui.LstItems.SelectedItem
    $ui.DetailPanel.Visibility = if ($it) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($it) { 'Collapsed' } else { 'Visible' }
    if (-not $it) { return }
    $ui.DetailPanel.DataContext = $null; $ui.DetailPanel.DataContext = $it
    $ui.TxtFacts.Text = "Version $(if ($it.Version) { "$($it.Version) (from $($it.VersionFrom))" } else { 'not known' })`n$($it.Info)"
    $ui.TxtWinget.Text = if ($it.State -eq 'Skipped') { 'You said this program isn''t on winget.' }
        elseif ($it.WingetId) { "$($it.WingetName)`n$($it.WingetId)`nNewest: $(if ($it.Newest) { $it.Newest } else { 'not known' })$(if ($it.CheckedOn) { "`nChecked $([datetime]::Parse($it.CheckedOn, [Globalization.CultureInfo]::InvariantCulture).ToString('d MMM yyyy, HH:mm'))" })" }
        elseif ($it.State -eq 'NotFound') { 'Not found on winget by its name. Change match... searches it yourself.' }
        else { 'Not looked up yet. Check now looks it up.' }
    $ui.BtnDownload.IsEnabled = [bool]$it.WingetId -and -not $script:DownloadJob
    $ui.BtnDownload.Content = if ($it.State -eq 'Old') { "Download $($it.Newest)" } else { 'Download newest' }
    $ui.BtnHomepage.IsEnabled = [bool]$it.WingetId
    $ui.BtnCheckOne.IsEnabled = [bool]$it.Version -and -not $script:CheckJob
}
#endregion DETAIL

# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1280" Height="780" MinWidth="980" MinHeight="560" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnRescan" Content="Look again" ToolTip="Read the folders again"/>
          <Button x:Name="BtnCheck" Style="{StaticResource Accent}" Margin="0" ToolTip="Look every installer up on winget">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Check now"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Installer Version Checker" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="250"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="360"/></Grid.ColumnDefinitions>

      <!-- Folders -->
      <Border Style="{StaticResource Card}">
        <DockPanel Margin="12">
          <TextBlock DockPanel.Dock="Top" Text="Folders" Style="{StaticResource Head}" Margin="4,2,0,8"/>
          <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="BtnAddFolder" Content="Add folder..." Style="{StaticResource Small}" Margin="0,0,6,6"/>
            <Button x:Name="BtnRemoveFolder" Content="Remove folder" Style="{StaticResource Small}" Margin="0,0,0,6"/>
          </WrapPanel>
          <Grid>
            <TextBlock x:Name="TxtNoFolders" Text="No folders yet." Foreground="{Soft}" Margin="6,6"/>
            <ListBox x:Name="LstFolders" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel ToolTip="{Binding Path}">
                  <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Info}" Foreground="{Binding InfoBrush}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </DockPanel>
      </Border>

      <!-- Installers -->
      <DockPanel Grid.Column="2">
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock Text="Show" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbShow" Width="140" Margin="0" SelectedIndex="0">
              <ComboBoxItem Content="All"/><ComboBoxItem Content="Out of date"/><ComboBoxItem Content="Up to date"/><ComboBoxItem Content="Not found"/>
            </ComboBox>
          </StackPanel>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only installers with these words"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find an installer" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <Border x:Name="WorkPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <DockPanel>
            <Button x:Name="BtnStopWork" DockPanel.Dock="Right" Content="Stop" Style="{StaticResource Small}" Margin="14,0,0,0" VerticalAlignment="Center"/>
            <StackPanel VerticalAlignment="Center">
              <TextBlock x:Name="WorkLabel" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <ProgressBar x:Name="WorkBar" Height="8" Margin="0,8,0,0" Foreground="{Accent}" Background="{Band}" BorderThickness="0"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Border Style="{StaticResource Card}" Padding="6">
          <Grid>
            <TextBlock x:Name="TxtNoItems" Foreground="{Soft}" TextWrapping="Wrap" Margin="10,8"/>
            <ListBox x:Name="LstItems" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <TextBlock DockPanel.Dock="Left" Text="&#xE7B8;" FontFamily="Segoe MDL2 Assets" FontSize="20" Foreground="{Accent}" VerticalAlignment="Center" Margin="2,0,12,0"/>
                  <TextBlock DockPanel.Dock="Right" Text="{Binding StateText}" Foreground="{Binding StateBrush}" FontWeight="SemiBold" FontSize="12.5" VerticalAlignment="Center" Margin="12,0,6,0"/>
                  <StackPanel>
                    <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                  </StackPanel>
                </DockPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>

      <!-- Details -->
      <Border Grid.Column="4" Style="{StaticResource Card}">
        <Grid Margin="16,14">
          <TextBlock x:Name="TxtPick" Text="Pick an installer to see what winget has for it." Foreground="{Soft}" TextWrapping="Wrap"/>
          <ScrollViewer x:Name="DetailPanel" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,6,0">
              <TextBlock Text="{Binding Title}" FontSize="16" FontWeight="SemiBold" TextWrapping="Wrap"/>
              <TextBlock Text="{Binding Folder}" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,4,0,0"/>
              <TextBlock x:Name="TxtFacts" TextWrapping="Wrap" LineHeight="20" Margin="0,10,0,0"/>
              <TextBlock Text="{Binding StateText}" Foreground="{Binding StateBrush}" FontWeight="SemiBold" FontSize="15" TextWrapping="Wrap" Margin="0,10,0,0"/>
              <TextBlock Text="On winget" Style="{StaticResource Label}" Margin="0,14,0,4"/>
              <TextBlock x:Name="TxtWinget" TextWrapping="Wrap" LineHeight="20"/>
              <WrapPanel Margin="0,14,0,0">
                <Button x:Name="BtnDownload" Style="{StaticResource Accent}" Margin="0,0,6,6" ToolTip="Saves the newest installer in the same folder"/>
                <Button x:Name="BtnHomepage" Content="Homepage" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnShowFile" Content="Show in folder" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnMatch" Content="Change match..." Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Pick the right program on winget"/>
                <Button x:Name="BtnCheckOne" Content="Check this one" Style="{StaticResource Small}" Margin="0,0,6,6"/>
              </WrapPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1280, $area.Width * 0.74))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(780, $area.Height * 0.8))
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    $icon = Get-AssetImage 'Installer-Version-Checker.ico'
    if ($icon) { $window.Icon = $icon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnRescan', 'BtnCheck', 'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'BtnAddFolder', 'BtnRemoveFolder', 'TxtNoFolders', 'LstFolders',
                   'CmbShow', 'TxtFind', 'BtnClearFind', 'TxtFindHint', 'WorkPanel', 'BtnStopWork', 'WorkLabel', 'WorkBar', 'TxtNoItems', 'LstItems',
                   'TxtPick', 'DetailPanel', 'TxtFacts', 'TxtWinget', 'BtnDownload', 'BtnHomepage', 'BtnShowFile', 'BtnMatch', 'BtnCheckOne') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Installer-Version-Checker.png'

    $script:CheckTimer = New-Object Windows.Threading.DispatcherTimer
    $script:CheckTimer.Interval = [TimeSpan]::FromMilliseconds(300); $script:CheckTimer.Add_Tick({ Invoke-Safely { Update-Check } })
    $script:ReadTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ReadTimer.Interval = [TimeSpan]::FromMilliseconds(200); $script:ReadTimer.Add_Tick({ Invoke-Safely { Update-Read } })
    $script:DownloadTimer = New-Object Windows.Threading.DispatcherTimer
    $script:DownloadTimer.Interval = [TimeSpan]::FromMilliseconds(500); $script:DownloadTimer.Add_Tick({ Invoke-Safely { Update-Download } })

    $ui.LstItems.ItemsSource = $script:Items
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
    $view.Filter = [Predicate[object]]{
        param($i)
        switch ($script:UI.CmbShow.SelectedIndex) {
            1 { if ($i.State -ne 'Old') { return $false } }
            2 { if ($i.State -ne 'Current') { return $false } }
            3 { if ($i.State -notin 'NotFound', 'NoVersion', 'Skipped') { return $false } }
        }
        $q = $script:UI.TxtFind.Text.Trim().ToLowerInvariant()
        if (-not $q) { return $true }
        $all = "$($i.Product) $($i.FileName) $($i.WingetName) $($i.Folder)".ToLowerInvariant()
        foreach ($w in ($q -split '\s+')) { if (-not $all.Contains($w)) { return $false } }
        return $true
    }

    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows. Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
        $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        Save-AppSetting; & $setLook
        Set-Status 'Look saved. It is used the next time the app starts.'
    })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    $ui.BtnAddFolder.Add_Click({ Invoke-Safely { Add-Folder } })
    $ui.BtnRemoveFolder.Add_Click({ Invoke-Safely { Remove-Folder } })
    $ui.LstFolders.Add_SelectionChanged({ $ui.BtnRemoveFolder.IsEnabled = [bool]$ui.LstFolders.SelectedItem })
    $ui.BtnRescan.Add_Click({ Invoke-Safely { Read-Installers } })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-Check } })
    $ui.BtnStopWork.Add_Click({
        if ($script:ReadJob) { $script:ReadJob.Sync.Stop = $true; $ui.WorkLabel.Text = 'Stopping...' }
        if ($script:CheckJob) { $script:CheckJob.Stopped = $true; $ui.WorkLabel.Text = 'Stopping...' } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items).Refresh() })
    $ui.CmbShow.Add_SelectionChanged({ if ($script:UI) { [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items).Refresh() } })
    $ui.LstItems.Add_SelectionChanged({ Invoke-Safely { Show-Detail } })
    $ui.BtnDownload.Add_Click({ Invoke-Safely { Start-Download } })
    $ui.BtnHomepage.Add_Click({ Invoke-Safely { Open-Homepage } })
    $ui.BtnShowFile.Add_Click({ $it = $ui.LstItems.SelectedItem; if ($it) { Start-Process explorer.exe "/select,`"$($it.Path)`"" } })
    $ui.BtnMatch.Add_Click({ Invoke-Safely { Show-MatchDialog } })
    $ui.BtnCheckOne.Add_Click({ Invoke-Safely { $it = $ui.LstItems.SelectedItem; if ($it) { Start-Check @($it) } } })

    $window.Add_ContentRendered({
        Invoke-Safely {
            Read-Matches
            if (-not (Get-Folders)) { Show-Folders; Show-Items; Set-Status 'Add a folder of installers to start (Add folder...).' }
            else {
                Read-Installers {
                    if (@($script:Items | Where-Object { $_.Version -and -not $_.CheckedOn -and $_.State -ne 'Skipped' }).Count) { Start-Check }
                    else { Set-Status 'These are the answers from the last check. Check now asks winget again.' }
                }
            }
        }
    })
    $window.Add_Closing({ param($s, $e)
        if ($script:DownloadJob) { $e.Cancel = -not (Show-AppMessage 'A download is still going on. Close anyway?' 'Close' 'Close' 'Keep open'); if ($e.Cancel) { return } }
        if ($script:CheckJob) { $script:CheckJob.Stopped = $true }
        $b = $window.RestoreBounds
        if ($b.Width -gt 0 -and $b.Height -gt 0) {
            $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            Save-AppSetting
        }
    })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
