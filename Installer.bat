@echo off
rem ==========================================================================================
rem  Installation (ou mise a jour) de l'outil Prospection Outlook - version portable.
rem
rem  Double-clique ce fichier. Rien n'est installe dans Windows : pas de droits administrateur,
rem  pas de programme ajoute. Tout est copie dans un dossier de ton choix.
rem
rem  La fin du fichier (apres le marqueur PS-DEBUT) est un script PowerShell lu et execute par
rem  la commande ci-dessous : le fichier est autonome et peut etre partage seul.
rem ==========================================================================================
setlocal
title Installation de Prospection Outlook
set "INSTALLEUR=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s = [IO.File]::ReadAllText($env:INSTALLEUR); $i = $s.IndexOf('##PS-' + 'DEBUT##'); & ([scriptblock]::Create($s.Substring($i)))"
echo.
pause
exit /b

##PS-DEBUT##
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Depot GitLab Wavestone (projet interne : chaque utilisateur se connecte avec un jeton personnel en lecture)
$gitlab    = "https://gitlab.wavestone-app.com"
$cheminDepot = "raphael.deux/prospection-outlook"
$api       = "$gitlab/api/v4/projects/2202"
$branche   = "main"
# Jeton GitLab de l'utilisateur, chiffre par Windows (DPAPI : lisible seulement par ce compte sur ce poste).
# Partage avec l'interface (Parametres > Mettre a jour).
$fichierJeton = Join-Path $env:APPDATA "ProspectionOutlook\jeton-gitlab.txt"
# Variables d'environnement facultatives (installation automatisee / tests) :
#   PROSPECTION_DOSSIER        dossier d'installation (sinon : question)
#   PROSPECTION_DEV            O ou N : outils de developpement (sinon : question)
#   PROSPECTION_SANS_RACCOURCI 1 : ne pas creer de raccourcis
#   PROSPECTION_SANS_MEMOIRE   1 : ne pas memoriser le dossier d'installation
#   PROSPECTION_PROGRAMMES     dossier des programmes portables (defaut : %LOCALAPPDATA%\Programs)
#   PROSPECTION_SOURCE         dossier du code source (defaut : %LOCALAPPDATA%\prospection-outlook)
#   PROSPECTION_SANS_AUTOMAJ   1 : ne pas telecharger la derniere version de l'installeur
#   PROSPECTION_FORCER         1 : reinstaller meme si la version installee est deja la derniere
#   PROSPECTION_ARCHIVE        archive .zip locale du depot a installer a la place de la release (tests)
$parDefaut = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "Prospection"

function Etape { param([string]$t) Write-Host ""; Write-Host "== $t" -ForegroundColor Cyan }
function Ok    { param([string]$t) Write-Host "   OK  $t" -ForegroundColor Green }
function Info  { param([string]$t) Write-Host "       $t" }
function Alerte { param([string]$t) Write-Host "   /!\ $t" -ForegroundColor Yellow }

function Test-Jeton {
    # "ok", "refuse" (jeton invalide ou expire) ou "injoignable" (pas de reseau / VPN)
    param([string]$Jeton)
    try { Invoke-RestMethod $api -Headers @{ "PRIVATE-TOKEN" = $Jeton } -TimeoutSec 15 | Out-Null; return "ok" }
    catch {
        $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        if ($code -in 401, 403, 404) { return "refuse" } else { return "injoignable" }
    }
}

function Get-Jeton {
    # Jeton GitLab memorise ; demande a l'utilisateur la premiere fois (ou s'il a expire). $null si abandon.
    if ($script:jeton) { return $script:jeton }
    if (Test-Path $fichierJeton) {
        try {
            $ss = ConvertTo-SecureString ([string](Get-Content $fichierJeton -TotalCount 1)).Trim()
            $j = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
            $t = Test-Jeton $j
            if ($t -ne "refuse") { $script:jeton = $j; return $j }   # injoignable : on le garde, l'erreur viendra plus loin
            Write-Host "Ton jeton GitLab n'est plus accepte (expire ?) : il faut en creer un nouveau." -ForegroundColor Yellow
        } catch {}
    }
    $page = "$gitlab/-/user_settings/personal_access_tokens?name=Prospection%20Outlook&scopes=read_api,read_repository"
    Write-Host ""
    Write-Host "== Connexion au GitLab Wavestone (une seule fois)" -ForegroundColor Cyan
    Write-Host "       L'outil est publie sur $gitlab : il faut un jeton personnel en lecture seule."
    Write-Host "       1. La page de creation du jeton s'ouvre dans ton navigateur (connecte-toi si besoin)."
    Write-Host "       2. Les droits read_api et read_repository sont deja coches : choisis une date d'expiration"
    Write-Host "          (jusqu'a un an) puis clique sur 'Create token' (ou 'Creer un jeton')."
    Write-Host "       3. Copie le jeton affiche et colle-le ici (clic droit), puis Entree."
    Write-Host "       Le jeton est enregistre chiffre, pour ton compte Windows seulement."
    try { Start-Process $page } catch { Write-Host "       Page : $page" }
    for ($essai = 1; $essai -le 3; $essai++) {
        $ss = Read-Host "       Jeton GitLab" -AsSecureString
        $j = ([Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))).Trim()
        if (-not $j) { continue }
        $t = Test-Jeton $j
        if ($t -eq "ok") {
            New-Item -ItemType Directory -Force (Split-Path $fichierJeton) | Out-Null
            $chiffre = ConvertFrom-SecureString (ConvertTo-SecureString $j -AsPlainText -Force)
            [IO.File]::WriteAllText($fichierJeton, $chiffre, [Text.Encoding]::ASCII)
            Write-Host "   OK  Jeton GitLab enregistre" -ForegroundColor Green
            $script:jeton = $j
            return $j
        }
        if ($t -eq "injoignable") { Write-Host "   /!\ GitLab ne repond pas : verifie ta connexion (VPN ?)." -ForegroundColor Yellow; return $null }
        Write-Host "   /!\ Jeton refuse par GitLab, reessaie." -ForegroundColor Yellow
    }
    return $null
}

function Get-VersionPubliee {
    # Version publiee = derniere RELEASE GitLab (tag vX.Y.Z) : on installe ce tag, fige, et non la branche
    # main, qui peut contenir des changements en cours. $null si hors ligne, sans jeton ou sans release.
    try {
        $j = Get-Jeton
        if (-not $j) { return $null }
        $r = @(Invoke-RestMethod "$api/releases?order_by=released_at&sort=desc&per_page=1" -Headers @{ "PRIVATE-TOKEN" = $j } -TimeoutSec 15)[0]
        if (-not $r -or -not $r.tag_name) { return $null }
        return [pscustomobject]@{
            Sha  = [string]$r.tag_name   # nom historique du champ : c'est desormais le tag de la release
            Date = ([datetime]$r.released_at).ToLocalTime().ToString("dd/MM/yyyy")
            Ref  = [string]$r.tag_name
        }
    } catch { return $null }
}

function Get-Fichier {
    # Telechargement (API GitLab, avec le jeton) dans un dossier temporaire neuf, propre a cette installation
    param([string]$Url, [string]$Dossier, [string]$Nom = "archive.zip")
    $dest = Join-Path $Dossier $Nom
    $h = @{}; if ($Url.StartsWith($gitlab)) { $h["PRIVATE-TOKEN"] = Get-Jeton }
    Invoke-WebRequest -Uri $Url -OutFile $dest -UseBasicParsing -Headers $h
    return $dest
}

# ---------- 0. Mise a jour de l'installeur lui-meme ----------
# Une ancienne copie de ce fichier (telechargee il y a longtemps, ou deposee dans le dossier installe)
# recupere d'abord la derniere version publiee et l'execute a sa place : les corrections de
# l'installeur profitent ainsi a tout le monde. Sans connexion, cette version-ci est utilisee.
# IMPORTANT : ne jamais modifier les lignes AVANT le marqueur PS-DEBUT (en-tete batch). Le fichier
# peut etre remplace pendant qu'il s'execute ; cmd reprend sa lecture a la meme position et doit y
# retrouver les memes lignes ("echo.", "pause", "exit /b").
if ($env:PROSPECTION_SANS_AUTOMAJ -ne "1") {
    try {
        $marqueur = '##PS-' + 'DEBUT##'
        # Installeur de la derniere release (pas de la branche main), lu dans le depot GitLab
        $refInstalleur = $branche
        $derniere = Get-VersionPubliee
        if ($derniere) { $refInstalleur = $derniere.Ref }
        $distant = (Invoke-WebRequest "$api/repository/files/Installer.bat/raw?ref=$refInstalleur" -Headers @{ "PRIVATE-TOKEN" = (Get-Jeton) } -UseBasicParsing -TimeoutSec 20).Content
        if ($distant -is [byte[]]) { $distant = [Text.Encoding]::UTF8.GetString($distant) }
        $local = [IO.File]::ReadAllText($env:INSTALLEUR)
        $iD = $distant.IndexOf($marqueur); $iL = $local.IndexOf($marqueur)
        if ($iD -ge 0 -and $iL -ge 0 -and ($distant.Substring($iD) -replace "`r", "") -ne ($local.Substring($iL) -replace "`r", "")) {
            Write-Host "Une version plus recente de l'installeur est disponible : elle est utilisee." -ForegroundColor Cyan
            $env:PROSPECTION_SANS_AUTOMAJ = "1"
            # garde le texte complet de la version recente : c'est elle qui sera deposee dans le dossier installe
            $recent = Join-Path $env:TEMP ("prospection-installeur-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".bat")
            [IO.File]::WriteAllText($recent, ($distant -replace "`r?`n", "`r`n"), [Text.Encoding]::ASCII)
            $env:PROSPECTION_INSTALLEUR_RECENT = $recent
            & ([scriptblock]::Create($distant.Substring($iD)))
            return
        }
    } catch {
        # hors ligne, sans jeton ou GitLab indisponible : on continue avec cette version
    }
}

function Update-InstalleurLocal {
    # Depose la derniere version de l'installeur dans le dossier installe ("Programme\Installer ou mettre a jour.bat")
    param([string]$Dossier, [string]$Source)
    if (-not $Source -or -not (Test-Path $Source)) { $Source = $env:PROSPECTION_INSTALLEUR_RECENT }
    if (-not $Source -or -not (Test-Path $Source)) { $Source = $env:INSTALLEUR }
    $cible = Join-Path $Dossier "Programme\Installer ou mettre a jour.bat"
    if (-not (Test-Path $cible) -or (Get-FileHash $Source).Hash -ne (Get-FileHash $cible).Hash) {
        Copy-Item $Source $cible -Force -ErrorAction SilentlyContinue
    }
}

try {
    Write-Host "Installation de Prospection Outlook (version portable)" -ForegroundColor White
    Write-Host "Rien n'est installe dans Windows : tout est copie dans un dossier de ton choix."

    # ---------- 1. Prerequis ----------
    Etape "Verification des prerequis"
    Ok "Windows PowerShell $($PSVersionTable.PSVersion)"
    $outlookCom = Test-Path "Registry::HKEY_CLASSES_ROOT\Outlook.Application\CLSID"
    if ($outlookCom) {
        Ok "Outlook classique est installe"
    } else {
        Alerte "Outlook classique n'a pas ete trouve. L'outil en a besoin pour creer les brouillons."
        Info "Le 'nouvel Outlook' ne convient pas. L'installation continue quand meme."
    }
    $sig = @(Get-ChildItem "$env:APPDATA\Microsoft\Signatures" -Filter *.htm -ErrorAction SilentlyContinue)
    if ($sig.Count -gt 0) { Ok "$($sig.Count) signature(s) Outlook trouvee(s)" }
    else { Alerte "Aucune signature Outlook : cree-en une (Outlook > Fichier > Options > Courrier > Signatures)." }

    # ---------- 2. Dossier d'installation ----------
    # Une installation existante est recherchee, dans cet ordre :
    #   1. le dossier de ce fichier (cas de "Installer ou mettre a jour.bat" dans le dossier installe)
    #   2. le dossier memorise lors de la derniere installation (%LOCALAPPDATA%\ProspectionOutlook)
    #   3. la cible du raccourci "Prospection Outlook" (Bureau ou menu Demarrer)
    # Le dossier par defaut n'est propose que si aucune installation n'est trouvee.
    Etape "Dossier d'installation"
    $memoire = Join-Path $env:LOCALAPPDATA "ProspectionOutlook\installation.txt"
    # Installation existante : organisation actuelle (Programme\) ou ancienne (Scripts\ a la racine)
    function Test-Installation { param([string]$D) $D -and ((Test-Path (Join-Path $D "Programme\Scripts\Serveur-Interface.ps1")) -or (Test-Path (Join-Path $D "Scripts\Serveur-Interface.ps1"))) }
    $detecte = $null; $origine = ""
    $ici = Split-Path -Parent $env:INSTALLEUR
    if ((Split-Path -Leaf $ici) -eq "Programme") { $ici = Split-Path -Parent $ici }   # installeur range dans Programme\
    if (Test-Installation $ici) { $detecte = $ici; $origine = "dossier de ce fichier" }
    if (-not $detecte -and (Test-Path $memoire)) {
        $m = ([string](Get-Content $memoire -TotalCount 1 -Encoding UTF8)).Trim()
        if (Test-Installation $m) { $detecte = $m; $origine = "derniere installation" }
    }
    if (-not $detecte) {
        try {
            $wsh = New-Object -ComObject WScript.Shell
            foreach ($lnk in @((Join-Path ([Environment]::GetFolderPath("Desktop")) "Prospection Outlook.lnk"),
                               (Join-Path ([Environment]::GetFolderPath("Programs")) "Prospection Outlook.lnk"))) {
                if (-not (Test-Path $lnk)) { continue }
                # dossier de travail du raccourci (raccourci sans console : la cible est conhost.exe), sinon dossier de la cible
                $r = $wsh.CreateShortcut($lnk)
                foreach ($d in @($r.WorkingDirectory, (Split-Path -Parent $r.TargetPath))) {
                    if (Test-Installation $d) { $detecte = $d; $origine = "raccourci Prospection Outlook"; break }
                }
                if ($detecte) { break }
            }
        } catch {}
    }

    $dossier = $env:PROSPECTION_DOSSIER
    if (-not $dossier) {
        if ($detecte) {
            Ok "Installation existante trouvee ($origine) :"
            Info $detecte
            $reponse = Read-Host "       Appuie sur Entree pour la mettre a jour, ou tape un autre chemin"
            $dossier = if (("$reponse").Trim()) { ("$reponse").Trim().Trim('"') } else { $detecte }
        } else {
            Info "Dossier propose : $parDefaut"
            $reponse = Read-Host "       Appuie sur Entree pour l'accepter, ou tape un autre chemin"
            $dossier = if (("$reponse").Trim()) { ("$reponse").Trim().Trim('"') } else { $parDefaut }
        }
    }
    $dossier = [IO.Path]::GetFullPath($dossier)
    $miseAJour = Test-Installation $dossier
    $ancienneOrganisation = Test-Path (Join-Path $dossier "Scripts\Serveur-Interface.ps1")   # a ranger apres la copie
    New-Item -ItemType Directory -Force $dossier | Out-Null
    if ($miseAJour) { Ok "$dossier (installation existante : mise a jour, tes campagnes sont conservees)" }
    else { Ok $dossier }
    function Save-Memoire {
        # Memorise le dossier pour les prochaines mises a jour (fichier personnel, aucun droit requis)
        if ($env:PROSPECTION_SANS_MEMOIRE -eq "1") { return }
        New-Item -ItemType Directory -Force (Split-Path $memoire) | Out-Null
        [IO.File]::WriteAllText($memoire, $dossier, (New-Object Text.UTF8Encoding $false))
    }

    # ---------- Version : y a-t-il vraiment quelque chose a mettre a jour ? ----------
    # Compare la version installee (version.txt) a la derniere version publiee AVANT de telecharger.
    $publiee = Get-VersionPubliee
    if ($miseAJour) {
        $installee = ""
        $fv = Join-Path $dossier "Programme\version.txt"
        if (-not (Test-Path $fv)) { $fv = Join-Path $dossier "version.txt" }   # ancienne organisation
        if (Test-Path $fv) { $installee = ("" + (Get-Content $fv -TotalCount 1)).Trim().Split(" ")[0] }
        if ($publiee -and $installee -eq $publiee.Sha -and $env:PROSPECTION_FORCER -ne "1") {
            Ok "Deja a jour : version $($publiee.Sha) du $($publiee.Date)"
            $r = Read-Host "       Reinstaller quand meme ? (o/N)"
            if ("$r" -notmatch '^[oOyY]') {
                Update-InstalleurLocal -Dossier $dossier
                Save-Memoire
                Write-Host ""
                Write-Host "Rien a mettre a jour. Tes campagnes n'ont pas ete touchees." -ForegroundColor Green
                return
            }
        } elseif ($publiee) {
            Info "Version installee : $(if ($installee) { $installee } else { 'inconnue' })  ->  nouvelle version : $($publiee.Sha) du $($publiee.Date)"
        } else {
            Alerte "Impossible de verifier la derniere version (connexion ?) : installation de la version disponible."
        }
    }

    $dev = $env:PROSPECTION_DEV
    if (-not $dev) {
        Write-Host ""
        Info "Outils de developpement (Node.js portable + code source de l'interface) :"
        Info "inutiles pour utiliser l'outil, seulement pour le modifier."
        $dev = Read-Host "       Les installer aussi ? (o/N)"
    }
    $dev = $dev -match '^[oOyY]'

    # ---------- 3. Telechargement de l'outil ----------
    Etape "Telechargement de la derniere version"
    $tmp = Join-Path $env:TEMP ("prospection-install-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory $tmp | Out-Null
    # Archive du tag de la derniere release ; la branche main seulement si aucune release n'est joignable
    if ($env:PROSPECTION_ARCHIVE) {
        $zip = Join-Path $tmp "archive.zip"; Copy-Item $env:PROSPECTION_ARCHIVE $zip
        Alerte "Installation de l'archive locale $($env:PROSPECTION_ARCHIVE) (test)."
    } elseif ($publiee) {
        $zip = Get-Fichier -Url "$api/repository/archive.zip?sha=$($publiee.Ref)" -Dossier $tmp
    } elseif (Get-Jeton) {
        Alerte "Aucune release trouvee : installation de la version en cours de developpement (branche $branche)."
        $zip = Get-Fichier -Url "$api/repository/archive.zip?sha=$branche" -Dossier $tmp
    } else {
        throw "Pas de jeton GitLab valide : impossible de telecharger l'outil."
    }
    $extrait = Join-Path $tmp "extrait"
    Expand-Archive -Path $zip -DestinationPath $extrait
    $racineDepot = (Get-ChildItem $extrait -Directory | Select-Object -First 1).FullName
    $source = Join-Path $racineDepot "outil"
    if (-not (Test-Path (Join-Path $source "Programme\Interface\app\index.html"))) { throw "Archive incomplete (interface absente)." }
    $version = if ($publiee) { $publiee.Sha } else { "" }
    Ok "Version $(if ($version) { "$version du $($publiee.Date)" } else { 'courante' }) telechargee"

    # ---------- 4. Copie (sans toucher aux campagnes) ----------
    Etape "Installation des fichiers"
    # Organisation du dossier : a la racine, seulement le raccourci "Prospection Outlook", Campagnes\ (les donnees)
    # et LisezMoi.txt ; tout l'outil est dans Programme\ (copie en miroir, sauf son journal et les anciens scripts).
    & robocopy (Join-Path $source "Programme") (Join-Path $dossier "Programme") /MIR /XD Journal "Anciens scripts" /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Echec de la copie de Programme (code $LASTEXITCODE)" }
    Get-ChildItem $source -File | ForEach-Object { Copy-Item $_.FullName (Join-Path $dossier $_.Name) -Force }
    New-Item -ItemType Directory -Force (Join-Path $dossier "Campagnes") | Out-Null
    # Installeur de mise a jour : la derniere version (celle de l'archive), pas forcement ce fichier-ci
    Update-InstalleurLocal -Dossier $dossier -Source (Join-Path $racineDepot "Installer.bat")
    # version.txt : "<version> <date de la version>" (comparee a la version publiee lors des mises a jour)
    if ($version) { Set-Content (Join-Path $dossier "Programme\version.txt") "$version $($publiee.Date)" -Encoding ASCII }
    # Ancienne organisation (version 1.11 ou anterieure) : fichiers de l'outil ranges dans Programme\
    if ($ancienneOrganisation) {
        Etape "Rangement du dossier (nouvelle organisation)"
        foreach ($l in @(& (Join-Path $dossier "Programme\Scripts\Migrer-Dossier.ps1") -Dossier $dossier)) { Info $l }
        Ok "Dossier range : lance l'outil avec le raccourci 'Prospection Outlook'"
    }
    Save-Memoire
    # Fichiers telecharges : on retire la marque "provenant d'Internet" (sinon avertissements Windows)
    Get-ChildItem $dossier -Recurse -File -Include *.bat, *.ps1 | Unblock-File -ErrorAction SilentlyContinue
    Ok "Outil installe dans $dossier"
    $nbCampagnes = @(Get-ChildItem (Join-Path $dossier "Campagnes") -Directory | Where-Object { $_.Name -notlike "_*" }).Count
    # Raccourci "Prospection Outlook" dans le dossier (icone de l'outil) : c'est lui qu'on double-clique
    & (Join-Path $dossier "Programme\Scripts\Raccourci.ps1") -Lien (Join-Path $dossier "Prospection Outlook.lnk") -Dossier $dossier
    Ok "Raccourci 'Prospection Outlook' dans le dossier"
    if ($nbCampagnes) { Ok "$nbCampagnes campagne(s) existante(s) conservee(s)" }

    # ---------- 5. Raccourcis ----------
    if ($env:PROSPECTION_SANS_RACCOURCI -ne "1") {
        Etape "Raccourcis"
        # meme raccourci que dans le dossier : application sans fenetre noire, icone de l'outil
        $menu = Join-Path ([Environment]::GetFolderPath("Programs")) "Prospection Outlook.lnk"
        $bureau = Join-Path ([Environment]::GetFolderPath("Desktop")) "Prospection Outlook.lnk"
        foreach ($lnk in @($bureau, $menu)) { & (Join-Path $dossier "Programme\Scripts\Raccourci.ps1") -Lien $lnk -Dossier $dossier }
        Ok "Raccourci 'Prospection Outlook' sur le Bureau et dans le menu Demarrer"
    }

    # ---------- 6. Outils de developpement (optionnel) ----------
    if ($dev) {
        Etape "Outils de developpement (portables)"
        $programmes = if ($env:PROSPECTION_PROGRAMMES) { $env:PROSPECTION_PROGRAMMES } else { Join-Path $env:LOCALAPPDATA "Programs" }
        New-Item -ItemType Directory -Force $programmes | Out-Null

        # Node.js : derniere version LTS, zip portable, empreinte SHA-256 verifiee
        $lts = (Invoke-RestMethod "https://nodejs.org/dist/index.json" -TimeoutSec 30) | Where-Object { $_.lts } | Select-Object -First 1
        $nomNode = "node-$($lts.version)-win-x64"
        $dossierNode = Join-Path $programmes $nomNode
        if (Test-Path (Join-Path $dossierNode "node.exe")) {
            Ok "Node.js $($lts.version) deja present"
        } else {
            Info "Telechargement de Node.js $($lts.version) (environ 40 Mo)..."
            $zipNode = Get-Fichier -Url "https://nodejs.org/dist/$($lts.version)/$nomNode.zip" -Dossier $tmp -Nom "$nomNode.zip"
            $sommes = (Invoke-WebRequest "https://nodejs.org/dist/$($lts.version)/SHASUMS256.txt" -UseBasicParsing).Content
            if ($sommes -is [byte[]]) { $sommes = [Text.Encoding]::UTF8.GetString($sommes) }
            $attendu = (($sommes -split "`n") | Where-Object { $_ -match " $nomNode\.zip\s*$" }) -replace '\s.*', ''
            if (-not $attendu -or (Get-FileHash $zipNode -Algorithm SHA256).Hash -ne $attendu.ToUpper()) {
                throw "Empreinte de Node.js invalide : telechargement refuse."
            }
            Expand-Archive $zipNode -DestinationPath $programmes -Force
            Ok "Node.js $($lts.version) installe dans $dossierNode"
        }

        # Code source : depot git si git est disponible, sinon copie de l'archive
        $dossierSource = if ($env:PROSPECTION_SOURCE) { $env:PROSPECTION_SOURCE } else { Join-Path $env:LOCALAPPDATA "prospection-outlook" }
        if (Test-Path (Join-Path $dossierSource "interface\package.json")) {
            Ok "Code source deja present : $dossierSource (non modifie)"
        } else {
            if (Get-Command git -ErrorAction SilentlyContinue) {
                & git clone --quiet "$gitlab/$cheminDepot.git" $dossierSource
                if ($LASTEXITCODE -ne 0) { throw "Echec du clonage du depot." }
                Ok "Depot clone dans $dossierSource"
            } else {
                Copy-Item $racineDepot $dossierSource -Recurse
                Ok "Code source copie dans $dossierSource (git absent : pas d'historique)"
            }
        }

        # Dependances de l'interface + raccourci "Developpement.cmd" (Node dans le PATH)
        $env:Path = "$dossierNode;$env:Path"
        if (-not (Test-Path (Join-Path $dossierSource "interface\node_modules"))) {
            Info "Installation des dependances de l'interface (npm install, quelques minutes)..."
            Push-Location (Join-Path $dossierSource "interface")
            try { & npm.cmd install --no-fund --no-audit 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { throw "npm install a echoue." } }
            finally { Pop-Location }
            Ok "Dependances installees"
        }
        $cmd = "@echo off`r`nset ""PATH=$dossierNode;%PATH%""`r`ncd /d ""%~dp0interface""`r`n" +
               "echo Environnement de developpement : Node.js $($lts.version) portable.`r`n" +
               "echo   npm run dev    interface en mode developpement`r`n" +
               "echo   npm run build  compile dans ..\outil\Programme\Interface\app`r`ncmd /k`r`n"
        Set-Content (Join-Path $dossierSource "Developpement.cmd") $cmd -Encoding ASCII
        Ok "Ouvre $dossierSource\Developpement.cmd pour travailler sur l'interface"
    }

    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

    # Mise a jour lancee depuis l'interface sur un dossier a l'ancienne organisation : l'ancien script de mise a jour
    # chercherait le lanceur a son ancien emplacement, c'est donc ici qu'on relance l'application.
    if ($ancienneOrganisation -and $env:PROSPECTION_FORCER -eq "1" -and $env:PROSPECTION_DOSSIER) {
        $conhost = Join-Path $env:SystemRoot "System32\conhost.exe"
        Start-Process $conhost -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $dossier 'Programme\Scripts\Application.ps1')`" -SansFenetre" -WorkingDirectory $dossier
    }

    Write-Host ""
    Write-Host "Installation terminee." -ForegroundColor Green
    Write-Host "Pour demarrer : ouvre Outlook classique, puis double-clique 'Prospection Outlook' (sur le Bureau ou"
    Write-Host "dans $dossier). L'application s'ouvre dans sa propre fenetre, avec une icone pres de l'horloge"
    Write-Host "pour la rouvrir ou la quitter. Le guide d'utilisation est dans l'application."
    Write-Host "Pour mettre a jour plus tard : dans l'application, Parametres > Mettre a jour."
} catch {
    Write-Host ""
    Write-Host "ERREUR : $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Rien n'a ete supprime. Verifie ta connexion (VPN Wavestone ?) et ton jeton GitLab, puis relance l'installation."
    if ($tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    exit 1
}
