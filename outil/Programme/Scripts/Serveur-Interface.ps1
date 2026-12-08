# Petit serveur web LOCAL pour l'interface de prospection (Interface\app, compilee depuis le dossier
# interface\ du depot : React + shadcn/ui).
#
# Il relaie les scripts existants, qui restent le moteur, et lit/ecrit les fichiers des campagnes :
#   GET  /api/suivi     -> Suivi-Campagnes.ps1 -JsonPath ...   (lecture seule)
#   POST /api/generer   -> Build-Mail1.ps1 / Build-Relance.ps1 (cree des BROUILLONS, n'envoie rien)
#   POST /api/fichiers  -> contenu de contacts.csv et des textes Mail1..4 d'une campagne
#   PUT  /api/contacts  -> enregistre contacts.csv (UTF-8 avec BOM, separateur ;)
#   PUT  /api/texte     -> enregistre Textes\MailN.txt, ou le texte personnalise d'un contact (champ email)
#   PUT  /api/objet     -> objet d'une etape pour un ou plusieurs contacts (colonne SujetN de leurs lignes)
#   PUT  /api/parametres -> enregistre les reglages de la campagne (delai avant relance)
#   POST /api/ouvrir    -> ouvre le dossier de la campagne dans l'Explorateur
#   POST /api/outlook-brouillons -> affiche le dossier Brouillons dans Outlook
#   GET  /api/version   -> version installee / derniere version publiee sur GitLab (+ nouveautes) ; ?local=1 : sans GitLab
#   POST /api/jeton     -> verifie et enregistre (chiffre) le jeton GitLab personnel de l'utilisateur
#   POST /api/mettre-a-jour -> lance la mise a jour (installeur) puis redemarre l'interface
#   PUT  /api/issue     -> issue d'un contact (RDV, pas interesse...) dans issues.json
#   POST /api/outlook-reponse -> ouvre dans Outlook le dernier mail recu d'un contact
#   POST /api/campagnes -> cree une campagne a partir de Programme\Modele campagne
#   POST /api/campagnes/renommer -> renomme le dossier d'une campagne (mois, annee, titre)
#   POST /api/contacts/deplacer  -> deplace des contacts d'une campagne a une autre
#   GET  /api/bibliotheque -> Bibliotheque.ps1 : exemples de mails envoyes, par campagne et etape (lecture seule)
#   GET  /api/reprise   -> Importer-Campagne.ps1 -Lister : campagnes de collegues recues en copie (lecture seule)
#   POST /api/reprise   -> Importer-Campagne.ps1 : cree une campagne a partir de ces mails, pour la poursuivre
#
# Securite : ecoute uniquement sur localhost, et chaque appel /api doit porter l'en-tete
# X-Prospection (un site web externe ne peut pas l'ajouter sans autorisation CORS, qu'on ne donne pas).
#
# Usage : normalement lance sans fenetre par Application.ps1 (raccourci "Prospection Outlook" ou Interface.bat),
# qui affiche une icone pres de l'horloge. Pour le depannage : "Interface.bat /console" le lance dans une
# fenetre noire, qui montre le journal en direct ; fermer cette fenetre arrete le serveur.

param(
    [int]$Port = 8765,
    [switch]$SansNavigateur,      # ne pas ouvrir le navigateur au demarrage
    [int]$ArretSiInactif = 0,     # minutes sans aucun appel de la page (fenetre fermee) avant arret ; 0 = jamais
    [string]$Journal              # fichier ou ecrire le journal (mode sans fenetre)
)

$ErrorActionPreference = "Stop"

if ($Journal) {
    # Journal du serveur sans fenetre : tout ce qui s'afficherait dans la fenetre noire. Garde petit : au-dela
    # de 1 Mo, l'ancien journal est renomme en .old.log (un seul ancien journal conserve).
    New-Item -ItemType Directory -Force (Split-Path $Journal) | Out-Null
    if ((Test-Path $Journal) -and (Get-Item $Journal).Length -gt 1MB) { Move-Item $Journal ([IO.Path]::ChangeExtension($Journal, ".old.log")) -Force }
    Start-Transcript -Path $Journal -Append | Out-Null
}

# Dossier de l'outil : <dossier Prospection>\Programme\Scripts -> Programme (outil) et dossier Prospection (racine)
$programme  = Split-Path -Parent $PSScriptRoot
$racine     = Split-Path -Parent $programme
$scripts    = $PSScriptRoot
$campagnes  = Join-Path $racine "Campagnes"
$appDir     = Join-Path $programme "Interface\app"
$utf8       = New-Object System.Text.UTF8Encoding $false
. (Join-Path $scripts "Commun.ps1")   # Complete-ObjetsVides (objets communs des contacts saisis sans objet)

if (-not (Test-Path (Join-Path $appDir "index.html"))) {
    throw "Interface introuvable ($appDir\index.html). Retelecharge l'outil complet, ou compile-la depuis le dossier interface\ du depot avec : npm run build"
}

function Invoke-ScriptEnfant {
    # Lance un script dans un PowerShell separe (Outlook COM isole du serveur) et renvoie
    # son journal (sortie console) et son code de sortie.
    param([string]$Commande)
    $wrapper = "[Console]::OutputEncoding = [Text.Encoding]::UTF8; `$ProgressPreference = 'SilentlyContinue'; " +
               "try { $Commande; exit 0 } catch { Write-Output ('ERREUR : ' + `$_.Exception.Message); exit 1 }"
    $encode = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapper))

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "powershell.exe"
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encode"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8

    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    $journal = ($out.Result + $err.Result).Trim()
    return [pscustomobject]@{ Code = $p.ExitCode; Journal = $journal }
}

# Chaine PowerShell entre quotes. PowerShell traite AUSSI les apostrophes typographiques (U+2018 a U+201B,
# ex. "L'offre" tape dans Word/Outlook) comme des quotes : elles sont doublees comme l'apostrophe droite,
# sinon un nom de campagne qui en contient casserait la commande (ou y injecterait du code).
function Q { param([string]$s) "'" + ($s -replace ("['" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B + "]"), '$0$0') + "'" }

# Depot GitLab Wavestone de l'outil (projet interne) et jeton personnel de l'utilisateur, chiffre par Windows
# (DPAPI) ; le meme fichier est lu par l'installeur.
$gitlab = "https://gitlab.wavestone-app.com"
$apiGitLab = "$gitlab/api/v4/projects/2202"
$fichierJeton = Join-Path $env:APPDATA "ProspectionOutlook\jeton-gitlab.txt"

function Get-JetonGitLab {
    if (-not (Test-Path $fichierJeton)) { return $null }
    try {
        $ss = ConvertTo-SecureString ([string](Get-Content $fichierJeton -TotalCount 1)).Trim()
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
    } catch { return $null }
}

function Save-JetonGitLab {
    # Verifie le jeton aupres de GitLab puis l'enregistre chiffre. Renvoie "ok", "refuse" ou "injoignable".
    param([string]$Jeton)
    try { Invoke-RestMethod $apiGitLab -Headers @{ "PRIVATE-TOKEN" = $Jeton } -TimeoutSec 15 | Out-Null }
    catch {
        $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        if ($code -in 401, 403, 404) { return "refuse" } else { return "injoignable" }
    }
    New-Item -ItemType Directory -Force (Split-Path $fichierJeton) | Out-Null
    $chiffre = ConvertFrom-SecureString (ConvertTo-SecureString $Jeton -AsPlainText -Force)
    [IO.File]::WriteAllText($fichierJeton, $chiffre, [Text.Encoding]::ASCII)
    return "ok"
}

# Identifiant de ce demarrage du serveur : la page compare cette valeur avant et apres une mise a jour
# pour savoir que le NOUVEAU serveur repond (et se recharger toute seule), meme si la version ne change pas.
$instance = "$PID-$([DateTime]::UtcNow.Ticks)"

function Get-InfosVersion {
    # Version installee (version.txt : "<version> <date>") et derniere version publiee de l'outil : la
    # derniere release GitLab (tag vX.Y.Z), seule version installee par l'installeur.
    # -Locale : sans interroger GitLab (attente du redemarrage)
    # jeton : "absent" (jamais saisi), "refuse" (expire / revoque), "ok", ou $null (non verifie / injoignable)
    param([switch]$Locale)
    $installee = $null
    $fv = Join-Path $programme "version.txt"
    if (Test-Path $fv) {
        $l = ("" + (Get-Content $fv -TotalCount 1)).Trim().Split(" ")
        $installee = [ordered]@{ version = $l[0]; date = if ($l.Count -gt 1) { $l[1] } else { "" } }
    }
    $publiee = $null; $release = $null; $etatJeton = $null
    $j = Get-JetonGitLab
    if (-not $j) { $etatJeton = "absent" }
    elseif (-not $Locale) { try {
        $r = @(Invoke-RestMethod "$apiGitLab/releases?order_by=released_at&sort=desc&per_page=1" -Headers @{ "PRIVATE-TOKEN" = $j } -TimeoutSec 10)[0]
        $etatJeton = "ok"
        if ($r -and $r.tag_name) {
            $date = ([datetime]$r.released_at).ToLocalTime().ToString("dd/MM/yyyy")
            $publiee = [ordered]@{ version = [string]$r.tag_name; date = $date }
            $release = [ordered]@{ nom = [string]$r.name; notes = [string]$r.description; url = [string]$r._links.self; date = $date }
        }
    } catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -in 401, 403) { $etatJeton = "refuse" }
    } }
    $aJour = if ($installee -and $publiee) { $installee.version -eq $publiee.version } else { $null }
    return [ordered]@{ installee = $installee; publiee = $publiee; aJour = $aJour; release = $release; dossier = $racine; instance = $instance; jeton = $etatJeton }
}

# Script lance (dans une fenetre visible) pour mettre a jour depuis l'interface : arrete ce serveur et sa
# fenetre, lance l'installeur en mode mise a jour sur ce dossier, puis redemarre l'interface.
$scriptMiseAJour = @'
param([int]$ServeurPid, [string]$Dossier, [int]$Port = 8765, [switch]$SansInstallation)
$Host.UI.RawUI.WindowTitle = "Mise a jour de Prospection Outlook"
if ($SansInstallation) { Write-Host "Redemarrage de l'interface (nouvelle version des scripts detectee)..." -ForegroundColor Cyan }
else { Write-Host "Mise a jour de Prospection Outlook en cours : ne ferme pas cette fenetre." -ForegroundColor Cyan }
Start-Sleep -Seconds 1
$parent = (Get-CimInstance Win32_Process -Filter "ProcessId=$ServeurPid" -ErrorAction SilentlyContinue).ParentProcessId
Stop-Process -Id $ServeurPid -Force -ErrorAction SilentlyContinue
if ($parent) {
    $p = Get-Process -Id $parent -ErrorAction SilentlyContinue
    if ($p -and $p.ProcessName -eq "cmd") { Stop-Process -Id $parent -Force -ErrorAction SilentlyContinue }
}
if (-not $SansInstallation) {
    $env:PROSPECTION_DOSSIER = $Dossier; $env:PROSPECTION_DEV = "N"; $env:PROSPECTION_FORCER = "1"
    cmd /c "`"$Dossier\Programme\Installer ou mettre a jour.bat`" < nul"
    $env:PROSPECTION_DOSSIER = $null; $env:PROSPECTION_DEV = $null; $env:PROSPECTION_FORCER = $null
}
$env:PROSPECTION_SANS_NAVIGATEUR = "1"
# relance de l'application sans fenetre noire (lanceur via conhost --headless) ; a defaut, Interface.bat
$lanceur = Join-Path $Dossier "Programme\Scripts\Application.ps1"
$conhost = Join-Path $env:SystemRoot "System32\conhost.exe"
if ((Test-Path $lanceur) -and (Test-Path $conhost)) {
    Start-Process -FilePath $conhost -ArgumentList "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$lanceur`" -Port $Port -SansFenetre" -WorkingDirectory $Dossier
} else {
    Start-Process -FilePath (Join-Path $Dossier "Programme\Interface.bat") -ArgumentList "-Port $Port" -WorkingDirectory $Dossier
}
Write-Host ""
Write-Host "Termine : l'interface redemarre, la page va se recharger." -ForegroundColor Green
Start-Sleep -Seconds 4
'@

function Get-DossierCampagne {
    # Verifie que le nom designe bien un sous-dossier direct de Campagnes\ (pas de ..\ etc.)
    param([string]$Nom)
    if ([string]::IsNullOrWhiteSpace($Nom) -or $Nom -match '[\\/]' -or $Nom -like '..*') { return $null }
    $d = Join-Path $campagnes $Nom
    if ((Test-Path $d -PathType Container) -and (Test-Path (Join-Path $d "contacts.csv"))) { return $d }
    return $null
}

$colonnesStandard = @("Civilite", "Prenom", "Nom", "Entreprise", "Telephone", "Email", "CC", "Sujet1", "Sujet2", "Sujet3", "Sujet4")
$utf8Bom = New-Object System.Text.UTF8Encoding $true   # BOM : Excel affiche correctement les accents

function Read-TextesPersonnalises {
    # Textes\personnalises.json d'une campagne -> [ordered]@{ email = [ordered]@{ "etape" = texte } } (modifiable)
    param([string]$Dossier)
    $res = [ordered]@{}
    $f = Join-Path $Dossier "Textes\personnalises.json"
    if (Test-Path $f) {
        $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $j.PSObject.Properties) {
            $etapes = [ordered]@{}
            foreach ($e in $p.Value.PSObject.Properties) { if ([string]$e.Value) { $etapes[$e.Name] = [string]$e.Value } }
            if ($etapes.Count) { $res[$p.Name.Trim().ToLower()] = $etapes }
        }
    }
    return $res
}

function Read-Parametres {
    # parametres.json d'une campagne -> [ordered]@{ DelaiRelanceJours = 3; Objets = @(4 objets communs) ... }
    param([string]$Dossier)
    $res = [ordered]@{}
    $f = Join-Path $Dossier "parametres.json"
    if (Test-Path $f) {
        try { (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $res[$_.Name] = $_.Value } } catch {}
    }
    return $res
}

function Save-Parametres {
    # Reecrit parametres.json en gardant tous les reglages (delai, objets communs...)
    param([string]$Dossier, $Parametres)
    Write-FichierCampagne -Chemin (Join-Path $Dossier "parametres.json") -Contenu ([pscustomobject]$Parametres | ConvertTo-Json -Depth 4)
}

function Read-Corps { param($Req) (New-Object IO.StreamReader($Req.InputStream, $utf8)).ReadToEnd() | ConvertFrom-Json }

function Write-FichierCampagne {
    # Un fichier verrouille (ouvert dans Excel) fait echouer l'OUVERTURE, avant toute ecriture : le
    # fichier reste intact et l'utilisateur recoit un message clair.
    param([string]$Chemin, [string]$Contenu)
    try {
        [IO.File]::WriteAllText($Chemin, $Contenu, $utf8Bom)
    } catch [System.IO.IOException] {
        throw "Impossible d'enregistrer $(Split-Path $Chemin -Leaf) : le fichier est ouvert dans Excel ou un autre programme. Ferme-le puis reessaie."
    }
}

function ConvertTo-ChampCsv {
    param([string]$Valeur)
    $v = ([string]$Valeur) -replace "[\r\n]+", " "
    if ($v -match '[;"]') { return '"' + ($v -replace '"', '""') + '"' }
    return $v
}

function Send-Reponse {
    param($Ctx, [int]$Statut, [byte[]]$Corps, [string]$Type)
    $r = $Ctx.Response
    $r.StatusCode = $Statut
    $r.ContentType = $Type
    $r.Headers["Cache-Control"] = "no-store"
    $r.ContentLength64 = $Corps.Length
    $r.OutputStream.Write($Corps, 0, $Corps.Length)
    $r.OutputStream.Close()
}

function Send-Json {
    param($Ctx, [int]$Statut, $Objet, [switch]$Brut)
    $json = if ($Brut) { [string]$Objet } else { $Objet | ConvertTo-Json -Depth 6 }
    Send-Reponse -Ctx $Ctx -Statut $Statut -Corps $utf8.GetBytes($json) -Type "application/json; charset=utf-8"
}

$types = @{ ".html" = "text/html; charset=utf-8"; ".js" = "text/javascript; charset=utf-8"; ".css" = "text/css; charset=utf-8";
            ".svg" = "image/svg+xml"; ".png" = "image/png"; ".ico" = "image/x-icon"; ".woff2" = "font/woff2"; ".json" = "application/json" }

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try { $listener.Start() } catch {
    throw "Impossible d'ouvrir le port $Port (l'interface est peut-etre deja ouverte dans une autre fenetre)."
}
$url = "http://localhost:$Port/"
Write-Host "$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss') Interface de prospection disponible sur $url"
if ($ArretSiInactif -le 0) { Write-Host "Laisse cette fenetre ouverte pendant l'utilisation. La fermer arrete l'interface." }
# PROSPECTION_SANS_NAVIGATEUR : redemarrage apres une mise a jour lancee depuis l'interface (la page
# deja ouverte se recharge seule, inutile d'ouvrir un nouvel onglet)
if (-not $SansNavigateur -and $env:PROSPECTION_SANS_NAVIGATEUR -ne "1") { Start-Process $url }
$env:PROSPECTION_SANS_NAVIGATEUR = $null

# Ce script est charge en memoire au demarrage : si une nouvelle version est installee pendant que
# l'interface tourne (mise a jour, Deployer.ps1), le serveur se relance tout seul pour l'utiliser.
# Sans ca, la page (nouvelle) appellerait des routes que l'ancien serveur ne connait pas.
$versionDuCode = (Get-Item $PSCommandPath).LastWriteTimeUtc
$redemarrageLance = $false
function Start-Redemarrage {
    $f = [IO.Path]::Combine($env:TEMP, "prospection-redemarrage-$([guid]::NewGuid().ToString('N').Substring(0, 8)).ps1")
    [IO.File]::WriteAllText($f, $scriptMiseAJour, [Text.Encoding]::ASCII)
    Write-Host "$(Get-Date -Format HH:mm:ss) Nouvelle version des scripts detectee : redemarrage de l'interface."
    Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$f`" -ServeurPid $PID -Dossier `"$racine`" -Port $Port -SansInstallation" -WindowStyle Minimized
}

try {
    # Attente des requetes par tranches de 15 s, pour pouvoir s'arreter seul quand la page ne donne plus signe de
    # vie (fenetre fermee : elle appelle /api/ping toutes les 30 s tant qu'elle est ouverte).
    $derniereActivite = Get-Date
    $attente = $null
    while ($listener.IsListening) {
        if (-not $attente) { $attente = $listener.BeginGetContext($null, $null) }
        if (-not $attente.AsyncWaitHandle.WaitOne(15000)) {
            if ($ArretSiInactif -gt 0 -and ((Get-Date) - $derniereActivite).TotalMinutes -ge $ArretSiInactif) {
                Write-Host "$(Get-Date -Format HH:mm:ss) Fenetre fermee depuis $ArretSiInactif min : arret de l'interface."
                break
            }
            continue
        }
        $ctx = $listener.EndGetContext($attente)
        $attente = $null
        $derniereActivite = Get-Date
        $req = $ctx.Request
        $chemin = $req.Url.AbsolutePath
        try {
            if ($chemin.StartsWith("/api/")) {
                if (-not $req.Headers["X-Prospection"]) { Send-Json $ctx 403 @{ erreur = "Requete refusee." }; continue }

                if (-not $redemarrageLance -and (Get-Item $PSCommandPath).LastWriteTimeUtc -ne $versionDuCode) {
                    $redemarrageLance = $true
                    Start-Redemarrage
                }
                if ($redemarrageLance) {
                    Send-Json $ctx 503 @{ erreur = "L'outil vient d'etre mis a jour : l'interface redemarre."; redemarrage = $true }
                    continue
                }

                if ($chemin -eq "/api/ping") {
                    # signe de vie de la page ouverte (voir l'arret automatique plus haut)
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/bibliotheque" -and $req.HttpMethod -eq "GET") {
                    # Bibliotheque de mails type : un exemple de mail envoye par campagne et par etape (Outlook, lecture seule)
                    Write-Host "$(Get-Date -Format HH:mm:ss) Lecture de la bibliotheque de mails..."
                    $tmp = [IO.Path]::Combine($env:TEMP, "prospection-biblio-$([guid]::NewGuid().ToString('N')).json")
                    $res = Invoke-ScriptEnfant "& $(Q (Join-Path $scripts 'Bibliotheque.ps1')) -JsonPath $(Q $tmp)"
                    if ($res.Code -eq 0 -and (Test-Path $tmp)) {
                        Send-Json $ctx 200 ([IO.File]::ReadAllText($tmp, $utf8)) -Brut
                    } else {
                        Send-Json $ctx 500 @{ erreur = "Lecture de la bibliotheque impossible : $(($res.Journal -replace '^ERREUR : ', '').Trim())" }
                    }
                    Remove-Item $tmp -ErrorAction SilentlyContinue
                    continue
                }

                if ($chemin -eq "/api/suivi" -and $req.HttpMethod -eq "GET") {
                    Write-Host "$(Get-Date -Format HH:mm:ss) Lecture du suivi..."
                    $tmp = [IO.Path]::Combine($env:TEMP, "prospection-suivi-$([guid]::NewGuid().ToString('N')).json")
                    $res = Invoke-ScriptEnfant "& $(Q (Join-Path $scripts 'Suivi-Campagnes.ps1')) -SansRapport -JsonPath $(Q $tmp)"
                    if ($res.Code -eq 0 -and (Test-Path $tmp)) {
                        Send-Json $ctx 200 ([IO.File]::ReadAllText($tmp, $utf8)) -Brut
                    } else {
                        Send-Json $ctx 500 @{ erreur = "Le suivi a echoue."; journal = $res.Journal }
                    }
                    Remove-Item $tmp -ErrorAction SilentlyContinue
                    continue
                }

                if ($chemin -eq "/api/generer" -and $req.HttpMethod -eq "POST") {
                    $lecteur = New-Object IO.StreamReader($req.InputStream, $utf8)
                    $corps = $lecteur.ReadToEnd() | ConvertFrom-Json
                    $dossier = Get-DossierCampagne $corps.campagne
                    $etape = [int]$corps.etape
                    if (-not $dossier -or $etape -notin 1..4) { Send-Json $ctx 400 @{ erreur = "Campagne ou etape invalide." }; continue }

                    Write-Host "$(Get-Date -Format HH:mm:ss) Generation Mail$etape - $($corps.campagne)..."
                    $cmd = if ($etape -eq 1) { "& $(Q (Join-Path $scripts 'Build-Mail1.ps1')) -Campagne $(Q $dossier)" }
                           else { "& $(Q (Join-Path $scripts 'Build-Relance.ps1')) -Campagne $(Q $dossier) -Etape $etape" }
                    $res = Invoke-ScriptEnfant $cmd
                    Write-Host $res.Journal
                    Send-Json $ctx 200 @{ ok = ($res.Code -eq 0); journal = $res.Journal }
                    continue
                }

                if ($chemin -eq "/api/fichiers" -and $req.HttpMethod -eq "POST") {
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    if (-not $dossier) { Send-Json $ctx 400 @{ erreur = "Campagne invalide." }; continue }
                    # contacts ajoutes a la main dans le CSV sans objet : objets communs (sinon "personnalises" et ignores)
                    $nbCompletes = Complete-ObjetsVides $dossier
                    if ($nbCompletes -gt 0) { Write-Host "$(Get-Date -Format HH:mm:ss) Objets communs donnes a $nbCompletes contact(s) - $($corps.campagne)" }
                    $csv = Join-Path $dossier "contacts.csv"
                    $entete = @((Get-Content $csv -Encoding UTF8 -TotalCount 1) -split ';' | ForEach-Object { $_.Trim('"') } | Where-Object { $_ })
                    $colonnes = @($colonnesStandard) + @($entete | Where-Object { $_ -notin $colonnesStandard })
                    $contacts = @(Import-Csv -Path $csv -Delimiter ';' -Encoding UTF8 | ForEach-Object {
                        $ligne = [ordered]@{}
                        foreach ($c in $colonnes) { $ligne[$c] = [string]$_.$c }
                        [pscustomobject]$ligne
                    })
                    $textes = @(foreach ($n in 1..4) {
                        $f = Join-Path $dossier "Textes\Mail$n.txt"
                        $contenu = if (Test-Path $f) { (Get-Content $f -Raw -Encoding UTF8) -replace "`r`n", "`n" } else { "" }
                        [pscustomobject]@{ etape = $n; contenu = [string]$contenu }
                    })
                    # textes personnalises : liste plate { email, etape, contenu } (plus simple a serialiser)
                    $personnalises = @(foreach ($p in (Read-TextesPersonnalises $dossier).GetEnumerator()) {
                        foreach ($e in $p.Value.GetEnumerator()) {
                            [pscustomobject]@{ email = $p.Key; etape = [int]$e.Key; contenu = ([string]$e.Value) -replace "`r`n", "`n" }
                        }
                    })
                    # objets communs des 4 etapes (parametres.json) ; absent pour une ancienne campagne : l'interface
                    # prend alors l'objet le plus frequent parmi les contacts
                    $objets = (Read-Parametres $dossier)["Objets"]
                    Send-Json $ctx 200 @{ colonnes = $colonnes; contacts = $contacts; textes = $textes; personnalises = $personnalises; objets = $objets }
                    continue
                }

                if ($chemin -eq "/api/contacts" -and $req.HttpMethod -eq "PUT") {
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    if (-not $dossier) { Send-Json $ctx 400 @{ erreur = "Campagne invalide." }; continue }
                    $colonnes = @($corps.colonnes | ForEach-Object { [string]$_ } | Where-Object { $_ })
                    foreach ($c in $colonnesStandard) { if ($c -notin $colonnes) { $colonnes += $c } }
                    $lignes = New-Object System.Collections.Generic.List[string]
                    $lignes.Add(($colonnes | ForEach-Object { ConvertTo-ChampCsv $_ }) -join ';')
                    foreach ($contact in @($corps.contacts)) {
                        $valeurs = foreach ($c in $colonnes) { ConvertTo-ChampCsv ([string]$contact.$c).Trim() }
                        if (($valeurs -join '').Trim()) { $lignes.Add($valeurs -join ';') }   # lignes entierement vides ignorees
                    }
                    Write-FichierCampagne -Chemin (Join-Path $dossier "contacts.csv") -Contenu (($lignes -join "`r`n") + "`r`n")
                    Write-Host "$(Get-Date -Format HH:mm:ss) Contacts enregistres - $($corps.campagne) ($($lignes.Count - 1) ligne(s))"
                    # Adresses corrigees (detectees par l'interface) : textes personnalises et issue sont ranges par adresse,
                    # ils suivent le contact. Sans ca, le contact perdait ses textes (Mail1 cree avec le texte commun).
                    $renommages = @(@($corps.renommages) | Where-Object { $_ } | ForEach-Object {
                        [pscustomobject]@{ Ancien = ([string]$_.ancien).Trim().ToLower(); Nouveau = ([string]$_.nouveau).Trim().ToLower() }
                    } | Where-Object { $_.Ancien -and $_.Nouveau -and $_.Ancien -ne $_.Nouveau })
                    if ($renommages.Count) {
                        try {
                            $perso = Read-TextesPersonnalises $dossier
                            $nb = 0
                            foreach ($r in $renommages) {
                                if ($perso.Contains($r.Ancien) -and -not $perso.Contains($r.Nouveau)) { $perso[$r.Nouveau] = $perso[$r.Ancien]; $perso.Remove($r.Ancien); $nb++ }
                            }
                            if ($nb) { Write-FichierCampagne -Chemin (Join-Path $dossier "Textes\personnalises.json") -Contenu ([pscustomobject]$perso | ConvertTo-Json -Depth 4) }
                            $fi = Join-Path $dossier "issues.json"
                            if (Test-Path $fi) {
                                $issues = [ordered]@{}
                                (Get-Content $fi -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $issues[$_.Name.Trim().ToLower()] = $_.Value }
                                $nbI = 0
                                foreach ($r in $renommages) {
                                    if ($issues.Contains($r.Ancien) -and -not $issues.Contains($r.Nouveau)) { $issues[$r.Nouveau] = $issues[$r.Ancien]; $issues.Remove($r.Ancien); $nbI++ }
                                }
                                if ($nbI) { Write-FichierCampagne -Chemin $fi -Contenu ([pscustomobject]$issues | ConvertTo-Json -Depth 4) }
                            }
                            foreach ($r in $renommages) { Write-Host "$(Get-Date -Format HH:mm:ss) Adresse corrigee : $($r.Ancien) -> $($r.Nouveau) (textes et issue suivent)" }
                        } catch { Write-Host "Textes personnalises non deplaces : $($_.Exception.Message)" -ForegroundColor Yellow }
                    }
                    Send-Json $ctx 200 @{ ok = $true; nb = $lignes.Count - 1 }
                    continue
                }

                if ($chemin -eq "/api/objet" -and $req.HttpMethod -eq "PUT") {
                    # Objet d'une etape pour les contacts donnes (colonne SujetN de leurs lignes dans contacts.csv), modifie
                    # depuis l'onglet Textes : un contact (objet personnalise) ou plusieurs (objet commun). Seules ces cases
                    # changent, le reste du fichier est reecrit a l'identique. C'est l'interface qui choisit les contacts
                    # (par ex. pas ceux qui ont deja recu ce mail, pour que le suivi le retrouve encore).
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    $etape = [int]$corps.etape
                    $emails = @(@($corps.emails) + @($corps.email) | ForEach-Object { ([string]$_).Trim().ToLower() } | Where-Object { $_ })
                    if (-not $dossier -or $etape -notin 1..4 -or ($emails.Count -eq 0 -and -not $corps.commun)) { Send-Json $ctx 400 @{ erreur = "Campagne, etape ou contacts invalides." }; continue }
                    $csv = Join-Path $dossier "contacts.csv"
                    $entete = @((Get-Content $csv -Encoding UTF8 -TotalCount 1) -split ';' | ForEach-Object { $_.Trim('"') } | Where-Object { $_ })
                    $colonnes = @($entete) + @($colonnesStandard | Where-Object { $_ -notin $entete })
                    $objet = ([string]$corps.objet) -replace "[\r\n]+", " "
                    $nb = 0
                    $lignes = New-Object System.Collections.Generic.List[string]
                    $lignes.Add(($colonnes | ForEach-Object { ConvertTo-ChampCsv $_ }) -join ';')
                    foreach ($contact in @(Import-Csv -Path $csv -Delimiter ';' -Encoding UTF8)) {
                        if (([string]$contact.Email).Trim().ToLower() -in $emails) {
                            $contact | Add-Member -NotePropertyName "Sujet$etape" -NotePropertyValue $objet.Trim() -Force
                            $nb++
                        }
                        $lignes.Add((($colonnes | ForEach-Object { ConvertTo-ChampCsv ([string]$contact.$_) }) -join ';'))
                    }
                    if ($nb -eq 0 -and -not $corps.commun) { Send-Json $ctx 404 @{ erreur = "Contact introuvable dans contacts.csv (adresse modifiee ?)." }; continue }
                    Write-FichierCampagne -Chemin $csv -Contenu (($lignes -join "`r`n") + "`r`n")
                    if ($corps.commun) {
                        # objet commun de l'etape : memorise dans parametres.json (donne aux contacts ajoutes ensuite)
                        $p = Read-Parametres $dossier
                        $objets = @(1..4 | ForEach-Object { if ($p["Objets"] -and @($p["Objets"]).Count -ge $_) { [string]@($p["Objets"])[$_ - 1] } else { $null } })
                        $objets[$etape - 1] = $objet.Trim()
                        $p["Objets"] = $objets
                        Save-Parametres $dossier $p
                    }
                    Write-Host "$(Get-Date -Format HH:mm:ss) Objet Mail$etape modifie pour $nb contact(s) - $($corps.campagne)"
                    Send-Json $ctx 200 @{ ok = $true; nb = $nb }
                    continue
                }

                if ($chemin -eq "/api/texte" -and $req.HttpMethod -eq "PUT") {
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    $etape = [int]$corps.etape
                    if (-not $dossier -or $etape -notin 1..4) { Send-Json $ctx 400 @{ erreur = "Campagne ou etape invalide." }; continue }
                    $contenu = (([string]$corps.contenu) -replace "`r`n", "`n") -replace "`n", "`r`n"
                    $email = ([string]$corps.email).Trim().ToLower()
                    if ($email) {
                        # Texte personnalise d'un contact (Textes\personnalises.json) ; contenu vide = retour au texte commun
                        $textes = Read-TextesPersonnalises $dossier
                        if (-not $textes.Contains($email)) { $textes[$email] = [ordered]@{} }
                        if ([string]::IsNullOrWhiteSpace($contenu)) { $textes[$email].Remove("$etape") } else { $textes[$email]["$etape"] = $contenu }
                        if ($textes[$email].Count -eq 0) { $textes.Remove($email) }
                        $f = Join-Path $dossier "Textes\personnalises.json"
                        New-Item -ItemType Directory -Force (Split-Path $f) | Out-Null
                        Write-FichierCampagne -Chemin $f -Contenu ([pscustomobject]$textes | ConvertTo-Json -Depth 4)
                        $quoi = if ([string]::IsNullOrWhiteSpace($contenu)) { "retire (texte commun)" } else { "enregistre" }
                        Write-Host "$(Get-Date -Format HH:mm:ss) Texte personnalise Mail$etape $quoi pour $email - $($corps.campagne)"
                        Send-Json $ctx 200 @{ ok = $true }
                        continue
                    }
                    $f = Join-Path $dossier "Textes\Mail$etape.txt"
                    New-Item -ItemType Directory -Force (Split-Path $f) | Out-Null
                    Write-FichierCampagne -Chemin $f -Contenu $contenu
                    Write-Host "$(Get-Date -Format HH:mm:ss) Texte Mail$etape enregistre - $($corps.campagne)"
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/parametres" -and $req.HttpMethod -eq "PUT") {
                    # Reglages propres a une campagne (parametres.json) : delai avant relance et/ou adresses
                    # en copie de tous les mails (cc). Seuls les champs envoyes sont modifies.
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    if (-not $dossier) { Send-Json $ctx 400 @{ erreur = "Campagne invalide." }; continue }
                    $aDelai = $corps.PSObject.Properties.Name -contains "delaiRelanceJours"
                    $aCc = $corps.PSObject.Properties.Name -contains "cc"
                    $delai = $corps.delaiRelanceJours -as [int]
                    if ($aDelai -and ($null -eq $delai -or $delai -lt 0 -or $delai -gt 90)) {
                        Send-Json $ctx 400 @{ erreur = "Delai invalide (entre 0 et 90 jours)." }; continue
                    }
                    $cc = @(([string]$corps.cc) -split '[;,\s]+' | Where-Object { $_ } | Select-Object -Unique)   # comme Split-Adresses (Commun.ps1)
                    $invalides = @($cc | Where-Object { $_ -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$' })
                    if ($aCc -and $invalides.Count) {
                        Send-Json $ctx 400 @{ erreur = "Adresse(s) en copie invalide(s) : $($invalides -join ', ')" }; continue
                    }
                    $p = Read-Parametres $dossier
                    if ($aDelai) { $p["DelaiRelanceJours"] = $delai }
                    if ($aCc) { $p["Cc"] = ($cc -join '; ') }
                    Save-Parametres $dossier $p
                    if ($aDelai) { Write-Host "$(Get-Date -Format HH:mm:ss) Delai avant relance : $delai jour(s) - $($corps.campagne)" }
                    if ($aCc) { Write-Host "$(Get-Date -Format HH:mm:ss) Copie de tous les mails : $(if ($cc.Count) { $cc -join '; ' } else { 'personne' }) - $($corps.campagne)" }
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/version" -and $req.HttpMethod -eq "GET") {
                    Send-Json $ctx 200 (Get-InfosVersion -Locale:($req.QueryString["local"] -eq "1"))
                    continue
                }

                if ($chemin -eq "/api/jeton" -and $req.HttpMethod -eq "POST") {
                    # Jeton GitLab colle dans Parametres : verifie puis enregistre chiffre (jamais ecrit dans le journal)
                    $jeton = ([string](Read-Corps $req).jeton).Trim()
                    if ($jeton -notmatch '^[\w\-\.]{10,200}$') { Send-Json $ctx 400 @{ erreur = "Ce n'est pas un jeton GitLab valide." }; continue }
                    $etat = Save-JetonGitLab $jeton
                    if ($etat -eq "refuse") { Send-Json $ctx 400 @{ erreur = "GitLab refuse ce jeton (expire, revoque ou mal copie)." }; continue }
                    if ($etat -eq "injoignable") { Send-Json $ctx 502 @{ erreur = "GitLab ne repond pas : verifie ta connexion (VPN ?)." }; continue }
                    Write-Host "$(Get-Date -Format HH:mm:ss) Jeton GitLab enregistre."
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/mettre-a-jour" -and $req.HttpMethod -eq "POST") {
                    if (-not (Get-JetonGitLab)) { Send-Json $ctx 400 @{ erreur = "Enregistre d'abord ton jeton GitLab." }; continue }
                    $installeur = Join-Path $programme "Installer ou mettre a jour.bat"
                    if (-not (Test-Path $installeur)) { Send-Json $ctx 404 @{ erreur = "Installeur introuvable dans le dossier de l'outil : retelecharge Installer.bat." }; continue }
                    $f = [IO.Path]::Combine($env:TEMP, "prospection-maj-$([guid]::NewGuid().ToString('N').Substring(0, 8)).ps1")
                    [IO.File]::WriteAllText($f, $scriptMiseAJour, [Text.Encoding]::ASCII)
                    Write-Host "$(Get-Date -Format HH:mm:ss) Mise a jour demandee depuis l'interface : le serveur va redemarrer."
                    Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$f`" -ServeurPid $PID -Dossier `"$racine`" -Port $Port"
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/issue" -and $req.HttpMethod -eq "PUT") {
                    # Issue d'un contact (RDV obtenu, pas interesse...) dans issues.json ; issue vide = rouvrir le contact
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    $email = ([string]$corps.email).Trim().ToLower()
                    if (-not $dossier -or -not $email) { Send-Json $ctx 400 @{ erreur = "Campagne ou contact invalide." }; continue }
                    $f = Join-Path $dossier "issues.json"
                    $issues = [ordered]@{}
                    if (Test-Path $f) {
                        try { (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $issues[$_.Name] = $_.Value } } catch {}
                    }
                    if ([string]::IsNullOrWhiteSpace($corps.issue)) {
                        $issues.Remove($email)
                    } else {
                        $issues[$email] = [ordered]@{ Issue = [string]$corps.issue; Note = [string]$corps.note; Le = (Get-Date).ToString("dd/MM/yyyy") }
                    }
                    Write-FichierCampagne -Chemin $f -Contenu ([pscustomobject]$issues | ConvertTo-Json -Depth 4)
                    Write-Host "$(Get-Date -Format HH:mm:ss) Issue '$($corps.issue)' pour $email - $($corps.campagne)"
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/outlook-reponse" -and $req.HttpMethod -eq "POST") {
                    # Ouvre dans Outlook le dernier mail recu de ce contact (sa reponse)
                    $corps = Read-Corps $req
                    $email = ([string]$corps.email).Trim().ToLower()
                    if ($email -notmatch '^[^@\s'']+@[^@\s'']+$') { Send-Json $ctx 400 @{ erreur = "Adresse invalide." }; continue }
                    $cmd = ". $(Q (Join-Path $scripts 'Commun.ps1')); " +
                           "`$ns = [Runtime.InteropServices.Marshal]::GetActiveObject('Outlook.Application').GetNamespace('MAPI'); " +
                           "`$l = Get-ReponsesRecues -Namespace `$ns -Adresses @($(Q $email)) -Depuis (Get-Date).AddYears(-1); " +
                           "`$m = `$l | Sort-Object ReceivedTime -Descending | Select-Object -First 1; " +
                           "if (-not `$m) { throw 'Aucun mail de ce contact dans la boite de reception ni ses sous-dossiers (archive ?)' }; `$m.Display()"
                    $res = Invoke-ScriptEnfant $cmd
                    if ($res.Code -eq 0) { Send-Json $ctx 200 @{ ok = $true } }
                    else { Send-Json $ctx 404 @{ erreur = ($res.Journal -replace '^ERREUR : ', '') } }
                    continue
                }

                if ($chemin -eq "/api/outlook-brouillons" -and $req.HttpMethod -eq "POST") {
                    # Affiche le dossier Brouillons dans la fenetre Outlook ouverte (pour relire et envoyer)
                    $cmd = "`$o = [Runtime.InteropServices.Marshal]::GetActiveObject('Outlook.Application'); " +
                           "`$f = `$o.GetNamespace('MAPI').GetDefaultFolder(16); `$e = `$o.ActiveExplorer(); " +
                           "if (`$e) { `$e.CurrentFolder = `$f; `$e.Activate() } else { `$f.Display() }"
                    $res = Invoke-ScriptEnfant $cmd
                    if ($res.Code -eq 0) { Send-Json $ctx 200 @{ ok = $true } }
                    else { Send-Json $ctx 500 @{ erreur = "Impossible d'ouvrir Outlook. Verifie qu'Outlook classique est ouvert." } }
                    continue
                }

                if ($chemin -eq "/api/ouvrir" -and $req.HttpMethod -eq "POST") {
                    # Ouvre le dossier de la campagne dans l'Explorateur
                    $corps = Read-Corps $req
                    $dossier = Get-DossierCampagne $corps.campagne
                    if (-not $dossier) { Send-Json $ctx 400 @{ erreur = "Campagne invalide." }; continue }
                    Invoke-Item $dossier
                    Send-Json $ctx 200 @{ ok = $true }
                    continue
                }

                if ($chemin -eq "/api/campagnes" -and $req.HttpMethod -eq "POST") {
                    # Nouvelle campagne = copie de Programme\Modele campagne, avec un contacts.csv vide (en-tetes seules)
                    $corps = (New-Object IO.StreamReader($req.InputStream, $utf8)).ReadToEnd() | ConvertFrom-Json
                    $nom = ([string]$corps.nom).Trim()
                    if (-not $nom -or $nom.StartsWith("_") -or $nom -match '[\\/:*?"<>|]' -or $nom -like '.*') {
                        Send-Json $ctx 400 @{ erreur = "Nom invalide (caracteres interdits : \ / : * ? `" < > |)." }; continue
                    }
                    $dest = Join-Path $campagnes $nom
                    if (Test-Path $dest) { Send-Json $ctx 409 @{ erreur = "Une campagne porte deja ce nom." }; continue }
                    Copy-Item (Join-Path $programme "Modele campagne") $dest -Recurse
                    $csv = Join-Path $dest "contacts.csv"
                    $entete = (Get-Content $csv -Encoding UTF8 -TotalCount 1)
                    [IO.File]::WriteAllText($csv, "$entete`r`n", (New-Object System.Text.UTF8Encoding $true))
                    Write-Host "$(Get-Date -Format HH:mm:ss) Nouvelle campagne creee : $nom"
                    Send-Json $ctx 200 @{ ok = $true; nom = $nom }
                    continue
                }

                if ($chemin -eq "/api/reprise" -and $req.HttpMethod -eq "GET") {
                    # Campagnes de collegues reperees dans la boite (mails recus en copie) : Importer-Campagne.ps1 -Lister
                    Write-Host "$(Get-Date -Format HH:mm:ss) Recherche des campagnes recues en copie..."
                    $tmp = [IO.Path]::Combine($env:TEMP, "prospection-reprise-$([guid]::NewGuid().ToString('N')).json")
                    $res = Invoke-ScriptEnfant "& $(Q (Join-Path $scripts 'Importer-Campagne.ps1')) -Lister -JsonPath $(Q $tmp)"
                    if ($res.Code -eq 0 -and (Test-Path $tmp)) {
                        Send-Json $ctx 200 ([IO.File]::ReadAllText($tmp, $utf8)) -Brut
                    } else {
                        Send-Json $ctx 500 @{ erreur = "Lecture de la boite mail impossible : $(($res.Journal -replace '^(?s).*ERREUR : ', '').Trim())" }
                    }
                    Remove-Item $tmp -ErrorAction SilentlyContinue
                    continue
                }

                if ($chemin -eq "/api/reprise" -and $req.HttpMethod -eq "POST") {
                    # Cree une campagne a partir des mails d'un collegue recus en copie (Importer-Campagne.ps1)
                    $corps = Read-Corps $req
                    $nom = ([string]$corps.nom).Trim()
                    $expediteur = ([string]$corps.expediteur).Trim().ToLower()
                    $motifs = @(@($corps.motifs) | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
                    if (-not $nom -or $nom.StartsWith("_") -or $nom -match '[\\/:*?"<>|]' -or $nom -like '.*') {
                        Send-Json $ctx 400 @{ erreur = "Nom invalide (caracteres interdits : \ / : * ? `" < > |)." }; continue
                    }
                    if ($expediteur -notmatch '^[^@\s'']+@[^@\s'']+$' -or $motifs.Count -eq 0) { Send-Json $ctx 400 @{ erreur = "Campagne a reprendre invalide." }; continue }
                    $dest = Join-Path $campagnes $nom
                    if (Test-Path $dest) { Send-Json $ctx 409 @{ erreur = "Une campagne porte deja ce nom." }; continue }
                    Write-Host "$(Get-Date -Format HH:mm:ss) Reprise d'une campagne de $expediteur -> $nom..."
                    $listeMotifs = "@(" + (($motifs | ForEach-Object { Q $_ }) -join ",") + ")"
                    $res = Invoke-ScriptEnfant ("& $(Q (Join-Path $scripts 'Importer-Campagne.ps1')) -Expediteur $(Q $expediteur) -Motif $listeMotifs " +
                        "-Dossier $(Q $dest) -Modele $(Q (Join-Path $programme 'Modele campagne'))")
                    Write-Host $res.Journal
                    if ($res.Code -eq 0 -and (Test-Path $dest)) { Send-Json $ctx 200 @{ ok = $true; nom = $nom; journal = $res.Journal } }
                    else { Send-Json $ctx 500 @{ erreur = (($res.Journal -split "`n" | Where-Object { $_ -match '^ERREUR : ' } | Select-Object -Last 1) -replace '^ERREUR : ', '').Trim(); journal = $res.Journal } }
                    continue
                }

                if ($chemin -eq "/api/campagnes/renommer" -and $req.HttpMethod -eq "POST") {
                    # Renomme le dossier d'une campagne ("AAAA-MM Titre"). Le suivi retrouve les mails par adresse et
                    # par objet, pas par nom de dossier : rien d'autre a modifier.
                    $corps = Read-Corps $req
                    $ancien = [string]$corps.campagne
                    $dossier = Get-DossierCampagne $ancien
                    $nom = ([string]$corps.nom).Trim()
                    if (-not $dossier) { Send-Json $ctx 400 @{ erreur = "Campagne invalide." }; continue }
                    if (-not $nom -or $nom.StartsWith("_") -or $nom -match '[\\/:*?"<>|]' -or $nom -like '.*') {
                        Send-Json $ctx 400 @{ erreur = "Nom invalide (caracteres interdits : \ / : * ? `" < > |)." }; continue
                    }
                    if ($nom -ceq $ancien) { Send-Json $ctx 200 @{ ok = $true; nom = $nom }; continue }
                    $memeNom = $nom -eq $ancien   # seules les majuscules changent : Windows voit le meme dossier
                    if (-not $memeNom -and (Test-Path (Join-Path $campagnes $nom))) { Send-Json $ctx 409 @{ erreur = "Une campagne porte deja ce nom." }; continue }
                    try {
                        if ($memeNom) {
                            $temp = "_renommage $([guid]::NewGuid().ToString('N').Substring(0, 8))"
                            Rename-Item -LiteralPath $dossier -NewName $temp
                            Rename-Item -LiteralPath (Join-Path $campagnes $temp) -NewName $nom
                        } else {
                            Rename-Item -LiteralPath $dossier -NewName $nom
                        }
                    } catch {
                        Send-Json $ctx 409 @{ erreur = "Impossible de renommer la campagne : un de ses fichiers ou son dossier est ouvert (Excel, Explorateur...). Ferme-le puis reessaie." }
                        continue
                    }
                    Write-Host "$(Get-Date -Format HH:mm:ss) Campagne renommee : $ancien -> $nom"
                    Send-Json $ctx 200 @{ ok = $true; nom = $nom }
                    continue
                }

                if ($chemin -eq "/api/contacts/deplacer" -and $req.HttpMethod -eq "POST") {
                    # Deplace des contacts (par adresse) d'une campagne a une autre : ajoutes en fin de liste de la cible
                    # avec ses objets communs, retires de la source. Leurs textes personnalises suivent ; leur issue
                    # (RDV, pas interesse...) reste propre a l'ancienne campagne et y est retiree.
                    # La cible est ecrite AVANT la source : en cas d'echec, un contact peut etre en double, jamais perdu.
                    $corps = Read-Corps $req
                    $source = Get-DossierCampagne $corps.source
                    $cible = Get-DossierCampagne $corps.cible
                    $emails = @(@($corps.emails) | ForEach-Object { ([string]$_).Trim().ToLower() } | Where-Object { $_ } | Select-Object -Unique)
                    if (-not $source -or -not $cible -or $source -eq $cible -or $emails.Count -eq 0) { Send-Json $ctx 400 @{ erreur = "Campagnes ou contacts invalides." }; continue }

                    $lireColonnes = { param($csv)
                        $entete = @((Get-Content $csv -Encoding UTF8 -TotalCount 1) -split ';' | ForEach-Object { $_.Trim('"') } | Where-Object { $_ })
                        @($entete) + @($colonnesStandard | Where-Object { $_ -notin $entete })
                    }
                    $ecrireCsv = { param($csv, $colonnes, $contacts)
                        $lignes = New-Object System.Collections.Generic.List[string]
                        $lignes.Add(($colonnes | ForEach-Object { ConvertTo-ChampCsv $_ }) -join ';')
                        foreach ($c in $contacts) { $lignes.Add((($colonnes | ForEach-Object { ConvertTo-ChampCsv ([string]$c.$_) }) -join ';')) }
                        Write-FichierCampagne -Chemin $csv -Contenu (($lignes -join "`r`n") + "`r`n")
                    }
                    $csvS = Join-Path $source "contacts.csv"; $csvC = Join-Path $cible "contacts.csv"
                    $contactsS = @(Import-Csv -Path $csvS -Delimiter ';' -Encoding UTF8)
                    $contactsC = @(Import-Csv -Path $csvC -Delimiter ';' -Encoding UTF8)
                    $aDeplacer = @($contactsS | Where-Object { ([string]$_.Email).Trim().ToLower() -in $emails })
                    if ($aDeplacer.Count -eq 0) { Send-Json $ctx 404 @{ erreur = "Contact introuvable dans contacts.csv (adresse modifiee ou non enregistree ?)." }; continue }
                    $dejaLa = @($contactsC | ForEach-Object { ([string]$_.Email).Trim().ToLower() } | Where-Object { $_ -in $emails })
                    if ($dejaLa.Count) { Send-Json $ctx 409 @{ erreur = "Deja dans la campagne $($corps.cible) : $($dejaLa -join ', ')" }; continue }

                    $colonnesC = & $lireColonnes $csvC
                    $nouveaux = foreach ($c in $aDeplacer) {
                        $l = [ordered]@{}
                        foreach ($col in $colonnesC) { $l[$col] = if ($col -match '^Sujet[1-4]$') { "" } else { ([string]$c.$col).Trim() } }
                        [pscustomobject]$l
                    }
                    try {
                        & $ecrireCsv $csvC $colonnesC (@($contactsC) + @($nouveaux))
                    } catch { Send-Json $ctx 409 @{ erreur = "Campagne $($corps.cible) : $($_.Exception.Message)" }; continue }
                    try {
                        & $ecrireCsv $csvS (& $lireColonnes $csvS) @($contactsS | Where-Object { ([string]$_.Email).Trim().ToLower() -notin $emails })
                    } catch {
                        Send-Json $ctx 409 @{ erreur = "Contact(s) ajoute(s) a $($corps.cible) mais pas retire(s) de $($corps.source) : $($_.Exception.Message)" }; continue
                    }
                    [void](Complete-ObjetsVides $cible)   # objets communs de la campagne cible

                    # textes personnalises : suivent le contact
                    $persoS = Read-TextesPersonnalises $source
                    $persoC = Read-TextesPersonnalises $cible
                    $nbPerso = 0
                    foreach ($e in $emails) { if ($persoS.Contains($e)) { $persoC[$e] = $persoS[$e]; $persoS.Remove($e); $nbPerso++ } }
                    if ($nbPerso) {
                        try {
                            New-Item -ItemType Directory -Force (Join-Path $cible "Textes") | Out-Null
                            Write-FichierCampagne -Chemin (Join-Path $cible "Textes\personnalises.json") -Contenu ([pscustomobject]$persoC | ConvertTo-Json -Depth 4)
                            Write-FichierCampagne -Chemin (Join-Path $source "Textes\personnalises.json") -Contenu ([pscustomobject]$persoS | ConvertTo-Json -Depth 4)
                        } catch { Write-Host "Textes personnalises non deplaces : $($_.Exception.Message)" -ForegroundColor Yellow }
                    }
                    # issue dans l'ancienne campagne : retiree
                    $fi = Join-Path $source "issues.json"
                    if (Test-Path $fi) {
                        try {
                            $issues = [ordered]@{}
                            (Get-Content $fi -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { if ($_.Name.Trim().ToLower() -notin $emails) { $issues[$_.Name] = $_.Value } }
                            Write-FichierCampagne -Chemin $fi -Contenu ([pscustomobject]$issues | ConvertTo-Json -Depth 4)
                        } catch {}
                    }
                    Write-Host "$(Get-Date -Format HH:mm:ss) $($aDeplacer.Count) contact(s) deplace(s) : $($corps.source) -> $($corps.cible)"
                    Send-Json $ctx 200 @{ ok = $true; nb = $aDeplacer.Count }
                    continue
                }

                Send-Json $ctx 404 @{ erreur = "Route inconnue." }
                continue
            }

            # Fichiers de l'interface (avec repli sur index.html)
            $relatif = [Uri]::UnescapeDataString($chemin.TrimStart('/')) -replace '/', '\'
            $fichier = if ($relatif) { [IO.Path]::GetFullPath((Join-Path $appDir $relatif)) } else { $null }
            if (-not $fichier -or -not $fichier.StartsWith($appDir, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path $fichier -PathType Leaf)) {
                $fichier = Join-Path $appDir "index.html"
            }
            $ext = [IO.Path]::GetExtension($fichier).ToLower()
            $type = if ($types.ContainsKey($ext)) { $types[$ext] } else { "application/octet-stream" }
            Send-Reponse -Ctx $ctx -Statut 200 -Corps ([IO.File]::ReadAllBytes($fichier)) -Type $type
        } catch {
            Write-Host "Erreur : $($_.Exception.Message)" -ForegroundColor Red
            try { Send-Json $ctx 500 @{ erreur = $_.Exception.Message } } catch {}
        }
    }
} finally {
    $listener.Stop()
    if ($Journal) { try { Stop-Transcript | Out-Null } catch {} }
}
