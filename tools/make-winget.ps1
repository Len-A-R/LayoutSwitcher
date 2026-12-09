# Generates winget manifests (schema 1.6.0) for a LayoutSwitcher release.
#
#   powershell -NoProfile -File tools\make-winget.ps1 -Version 2.3.0.0 `
#     -InstallerPath dist\LayoutSwitcher-Setup-2.3.0.0.exe -OutDir dist\winget
#
# The installer URL points to the GitHub release v<major.minor.patch>, so
# the manifests are valid once the release with this installer is published.
# Submit them with "wingetcreate submit <folder>" or as a pull request to
# https://github.com/microsoft/winget-pkgs.

param(
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$InstallerPath,
    [Parameter(Mandatory = $true)][string]$OutDir
)

$ErrorActionPreference = 'Stop'

$PackageId = 'LenAR.LayoutSwitcher'
$Repo = 'https://github.com/Len-A-R/LayoutSwitcher'
$Parts = $Version.Split('.')
$Tag = 'v' + ($Parts[0..2] -join '.')
$InstallerName = [IO.Path]::GetFileName($InstallerPath)
$Url = "$Repo/releases/download/$Tag/$InstallerName"
$Sha = (Get-FileHash -Algorithm SHA256 -LiteralPath $InstallerPath).Hash.ToUpperInvariant()
$Target = Join-Path $OutDir (Join-Path $PackageId $Version)
New-Item -ItemType Directory -Force -Path $Target | Out-Null

# winget expects UTF-8 without a byte order mark.
$Utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-Manifest([string]$Name, [string]$Text) {
    [IO.File]::WriteAllText((Join-Path $Target $Name), $Text.Replace("`r`n", "`n"), $Utf8)
}

Write-Manifest "$PackageId.yaml" @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.version.1.6.0.schema.json
PackageIdentifier: $PackageId
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: 1.6.0
"@

Write-Manifest "$PackageId.installer.yaml" @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.installer.1.6.0.schema.json
PackageIdentifier: $PackageId
PackageVersion: $Version
InstallerType: inno
Scope: user
InstallModes:
- interactive
- silent
- silentWithProgress
UpgradeBehavior: install
ProductCode: '{6F0D1E3A-5B7C-4C0B-9E55-4A1D9E2B7C11}_is1'
Installers:
- Architecture: x64
  InstallerUrl: $Url
  InstallerSha256: $Sha
- Architecture: x86
  InstallerUrl: $Url
  InstallerSha256: $Sha
ManifestType: installer
ManifestVersion: 1.6.0
"@

# English is the default locale (shown by winget and to the moderators),
# Russian is an additional one.
Write-Manifest "$PackageId.locale.en-US.yaml" @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.defaultLocale.1.6.0.schema.json
PackageIdentifier: $PackageId
PackageVersion: $Version
PackageLocale: en-US
Publisher: Len-A-R Soft
PublisherUrl: https://github.com/Len-A-R
PublisherSupportUrl: $Repo/issues
PrivacyUrl: $Repo#privacy-policy
Author: Len-A-R
PackageName: LayoutSwitcher
PackageUrl: $Repo
License: MIT
LicenseUrl: $Repo/blob/master/LICENSE
Copyright: Copyright (c) 2026 Len-A-R
ShortDescription: Keyboard layout switcher that also fixes typos, translates, recognizes text on the screen, dictates and reads aloud.
Description: A double Shift fixes a word or phrase typed in the wrong keyboard layout (Russian/English); automatic layout switching, also while typing. Typo and case correction, transliteration, templates, translation in place and web search of the selection. Text recognition in any screen area (Windows OCR or Tesseract, offline), offline voice dictation and neural text-to-speech, optional AI actions with a provider of your choice. Radial menu under the mouse wheel and the touchpad. Typed text is never stored or sent anywhere.
Moniker: layoutswitcher
Tags:
- keyboard
- keyboard-layout
- layout-switcher
- punto-switcher
- ocr
- russian
- text-to-speech
- typo
ReleaseNotesUrl: $Repo/releases/tag/$Tag
ManifestType: defaultLocale
ManifestVersion: 1.6.0
"@

Write-Manifest "$PackageId.locale.ru-RU.yaml" @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.locale.1.6.0.schema.json
PackageIdentifier: $PackageId
PackageVersion: $Version
PackageLocale: ru-RU
Publisher: Len-A-R Soft
PackageName: LayoutSwitcher
License: MIT
ShortDescription: Переключатель раскладки, который исправляет опечатки, переводит, распознаёт текст с экрана, диктует и читает вслух.
Description: Двойной Shift исправляет слово или фразу, набранные не в той раскладке; автопереключение раскладки, в том числе во время набора. Исправление опечаток и регистра, транслитерация, шаблоны, перевод прямо в поле ввода и поиск выделенного. Распознавание текста в любой области экрана (Windows OCR или Tesseract, без интернета), голосовой ввод и чтение вслух нейросетевым голосом без интернета, действия ИИ с сервисом на ваш выбор. Круговое меню под колёсиком мыши и на тачпаде. Набранный текст не сохраняется и никуда не отправляется.
Tags:
- клавиатура
- раскладка
- punto-switcher
- распознавание-текста
- russian
ReleaseNotesUrl: $Repo/releases/tag/$Tag
ManifestType: locale
ManifestVersion: 1.6.0
"@

Write-Output "winget manifests: $Target"
