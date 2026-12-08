# Publie une version de Prospection Outlook sur le GitLab Wavestone (depot de reference) :
#   - pousse main et le tag vX.Y.Z (cree sur HEAD s'il n'existe pas) ;
#   - cree la release GitLab avec les notes (affichees dans Parametres de l'interface) et un lien vers Installer.bat.
# -AussiGitHub : publie aussi la release sur l'ancien depot GitHub (transition : les installations encore
# reglees sur GitHub y trouvent la version qui les fait passer a GitLab).
#
# Jeton : celui que Git Credential Manager a memorise pour gitlab.wavestone-app.com (droit "api"), lu sans
# jamais etre affiche. Exemple :
#   powershell -File Publier.ps1 -Version 1.21.0 -Notes notes.md [-AussiGitHub]

param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Notes,
    [switch]$AussiGitHub
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$tag = "v" + $Version.TrimStart("v")
$api = "https://gitlab.wavestone-app.com/api/v4/projects/2202"
$web = "https://gitlab.wavestone-app.com/raphael.deux/prospection-outlook"
if (-not (Test-Path $Notes)) { throw "Notes introuvables : $Notes" }
if (git status --porcelain) { throw "Des modifications ne sont pas commitees." }

# Jeton GitLab depuis le gestionnaire d'identifiants (via un fichier : PowerShell 5.1 abime le texte envoye a git)
$env:GIT_TERMINAL_PROMPT = "0"; $env:GCM_INTERACTIVE = "never"
$req = [IO.Path]::GetTempFileName()
[IO.File]::WriteAllText($req, "protocol=https`nhost=gitlab.wavestone-app.com`n`n", [Text.Encoding]::ASCII)
$jeton = (cmd /c "git credential fill < `"$req`"" | Where-Object { $_ -like "password=*" }) -replace '^password=', ''
Remove-Item $req
if (-not $jeton) { throw "Aucun jeton GitLab memorise : fais d'abord un 'git push gitlab' (fenetre de connexion)." }
$h = @{ "PRIVATE-TOKEN" = $jeton }

if (-not (git tag -l $tag)) { git tag $tag; Write-Host "Tag $tag cree sur $(git rev-parse --short HEAD)" }
cmd /c "git push gitlab main $tag 2>&1" | Write-Host   # via cmd : PowerShell 5.1 prend la sortie de git (stderr) pour une erreur
if ($LASTEXITCODE) { throw "Echec du push vers GitLab." }

$corps = @{
    tag_name    = $tag
    name        = "Prospection Outlook $($tag.TrimStart('v'))"
    description = [IO.File]::ReadAllText((Resolve-Path $Notes), [Text.Encoding]::UTF8)
    assets      = @{ links = @(@{ name = "Installer.bat"; url = "$web/-/raw/$tag/Installer.bat?inline=false"; link_type = "package" }) }
} | ConvertTo-Json -Depth 5
$r = Invoke-RestMethod "$api/releases" -Method Post -Headers $h -ContentType "application/json; charset=utf-8" -Body ([Text.Encoding]::UTF8.GetBytes($corps))
Write-Host "Release GitLab publiee : $($r._links.self)" -ForegroundColor Green

if ($AussiGitHub) {
    $gh = Join-Path $env:LOCALAPPDATA "Programs\gh-2.104.0\bin\gh.exe"
    cmd /c "git push origin main $tag 2>&1" | Write-Host
    cmd /c "`"$gh`" release create $tag Installer.bat --verify-tag --title `"Prospection Outlook $($tag.TrimStart('v'))`" --notes-file `"$Notes`" 2>&1" | Write-Host
    if ($LASTEXITCODE) { throw "Echec de la release GitHub." }
    Write-Host "Release GitHub publiee aussi." -ForegroundColor Green
}
