# Reprise d'une campagne menee par un collegue, dont l'utilisateur etait en copie : les mails du collegue
# sont dans la Boite de reception (pas dans les Elements envoyes). Le script les retrouve et cree une
# campagne de l'outil, pour continuer la sequence (Mail3, Mail4...) depuis sa propre boite.
#
# Chaque mail recu cite les mails precedents du fil ("De : ... Envoye : ... Objet : ...") : l'historique de
# chaque prospect (dates, objets, textes des mails deja envoyes) est reconstitue a partir de ces citations,
# meme quand l'utilisateur n'etait pas en copie des premiers mails.
#
# Ce qui est cree dans le dossier de campagne :
#   - contacts.csv : un contact par prospect (destinataire unique du mail), Sujet1..SujetN = objets reels
#     des mails deja envoyes ; les etapes suivantes restent a rediger dans l'interface
#   - parametres.json : Expediteurs (le collegue : ses mails comptent comme envois de la campagne, cf.
#     Get-EnvoisAssocies dans Commun.ps1), Cc (le collegue, en copie des relances), Objets communs
#   - historique.json : dates des mails cites mais absents de la boite (cf. Get-HistoriqueImporte)
#   - Textes\MailN.txt : texte le plus frequent de chaque etape deja envoyee (pour reference)
#
# LECTURE SEULE dans Outlook : rien n'est cree, modifie ni envoye dans la messagerie.
#
#   .\Importer-Campagne.ps1 -Lister -JsonPath <fichier>      # campagnes de collegues reperees (JSON)
#   .\Importer-Campagne.ps1 -Expediteur nina.x@wavestone.com -Motif "<cle>" -Dossier <campagne a creer> -Modele <Modele campagne>

param(
    [switch]$Lister,
    [string]$JsonPath,
    [int]$Jours = 180,
    [string]$Expediteur,
    [string[]]$Motif,
    [string]$Dossier,
    [string]$Modele
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "Commun.ps1")

$PropSmtpExpediteur = "http://schemas.microsoft.com/mapi/proptag/0x5D01001F"   # PR_SENDER_SMTP_ADDRESS

function Get-ObjetNettoye {
    # objet sans caracteres invisibles (suffixe zero-width de l'outil) ni espaces insecables
    param([string]$Texte)
    $t = [regex]::Replace([string]$Texte, '[\u200B-\u200D\u2060\uFEFF]', '')
    return $t.Replace([string][char]0x00A0, ' ').Replace([string][char]0x202F, ' ').Trim()
}

function Get-CleMotif {
    # "Re: [TERRENA / Wavestone]  Proposition d'echange" -> "proposition d'echange" : ce qui est commun a
    # tous les mails d'une meme vague (sans RE/TR, sans le [Entreprise / ...] du debut, espaces reduits)
    param([string]$Objet)
    $t = Get-ObjetNettoye $Objet
    do { $avant = $t; $t = $t -replace '^(?i)\s*(re|tr|fw|fwd|aw|wg|rep)\s*:\s*', '' -replace '^\s*\[[^\]]*\]\s*', '' } while ($t -ne $avant)
    return (ConvertTo-CleObjet ($t -replace '\s+', ' ').Trim())
}

function Get-TableReception {
    # Lignes (EntryID, objet, destinataires, expediteur...) des mails recus depuis $Jours jours, dans la Boite
    # de reception et ses sous-dossiers. Lecture par Table Outlook : rapide, sans ouvrir chaque mail.
    param($Namespace)
    $depuis = (Get-Date).AddDays(-$Jours).ToUniversalTime().ToString("yyyy-MM-dd HH:mm")
    foreach ($f in (Get-DossiersReception $Namespace)) {
        try { $t = $f.GetTable("@SQL=""urn:schemas:httpmail:datereceived"" >= '$depuis'") } catch { continue }
        $t.Columns.RemoveAll()
        foreach ($c in "EntryID", "Subject", "To", "SenderName", "MessageClass", $PropSmtpExpediteur, "ReceivedTime") { [void]$t.Columns.Add($c) }
        $store = $f.StoreID
        while (-not $t.EndOfTable) {
            $a = $t.GetArray(2000)
            if ($null -eq $a) { break }
            for ($i = 0; $i -lt $a.GetLength(0); $i++) {
                if ([string]$a.GetValue($i, 4) -notlike "IPM.Note*" -or [string]$a.GetValue($i, 4) -like "IPM.Note.Rules*") { continue }
                [pscustomobject]@{
                    EntryID = [string]$a.GetValue($i, 0); Store = $store
                    Objet = [string]$a.GetValue($i, 1); A = [string]$a.GetValue($i, 2)
                    NomExpediteur = [string]$a.GetValue($i, 3)
                    Expediteur = ([string]$a.GetValue($i, 5)).Trim().ToLower()
                    Recu = $a.GetValue($i, 6)
                }
            }
        }
    }
}

function ConvertFrom-DateCitee {
    # Date d'un en-tete de mail cite : "jeudi 26 novembre 2026 17:52", "Monday, November 30, 2026 11:33 AM"...
    param([string]$Texte)
    $t = ($Texte -replace '\s+', ' ').Trim()
    $formats = @{
        "fr-FR" = @("dddd d MMMM yyyy HH:mm", "dddd d MMMM yyyy H:mm", "dddd d MMMM yyyy HH:mm:ss", "d MMMM yyyy HH:mm", "dd/MM/yyyy HH:mm", "dd/MM/yyyy HH:mm:ss", "dd/MM/yyyy H:mm")
        "en-US" = @("dddd, MMMM d, yyyy h:mm tt", "dddd, MMMM d, yyyy h:mm:ss tt", "dddd, MMMM d, yyyy HH:mm", "MMMM d, yyyy h:mm tt", "M/d/yyyy h:mm tt", "M/d/yyyy h:mm:ss tt")
        "en-GB" = @("dddd, d MMMM yyyy HH:mm", "dddd, d MMMM yyyy H:mm", "d MMMM yyyy HH:mm", "dd MMMM yyyy HH:mm")
    }
    $d = [datetime]::MinValue
    foreach ($c in "fr-FR", "en-US", "en-GB") {
        $ci = [Globalization.CultureInfo]::GetCultureInfo($c)
        if ([datetime]::TryParseExact($t, [string[]]$formats[$c], $ci, [Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$d)) { return $d }
    }
    foreach ($c in "fr-FR", "en-US") {
        $sansJour = $t -replace '^[^\d,]+,?\s+(?=\d|[A-Za-z]+\s+\d)', ''
        if ([datetime]::TryParse($sansJour, [Globalization.CultureInfo]::GetCultureInfo($c), [Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$d)) { return $d }
    }
    return $null
}

function Split-Fil {
    # Decoupe le corps d'un mail en messages : le texte du mail lui-meme puis chaque mail cite (en-tete
    # De/From + Envoye/Sent + Objet/Subject). Renvoie, du plus recent au plus ancien : De, Date, Objet, Texte
    # (le premier element, le mail lui-meme, n'a ni De ni Date ni Objet).
    param([string]$Corps)
    $lignes = @($Corps -split "\r?\n")
    $entetes = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $lignes.Count; $i++) {
        $m = [regex]::Match($lignes[$i], '^\s*\*?\s*(De|From)\s*\*?\s*:\s*(.+)$')
        if (-not $m.Success) { continue }
        $date = $null; $objet = $null; $fin = -1
        for ($j = $i + 1; $j -lt [Math]::Min($i + 8, $lignes.Count); $j++) {
            $md = [regex]::Match($lignes[$j], '^\s*\*?\s*(Envoy\u00e9|Envoye|Sent|Date)\s*\*?\s*:\s*(.+)$')
            if ($md.Success -and -not $date) { $date = ConvertFrom-DateCitee $md.Groups[2].Value }
            $mo = [regex]::Match($lignes[$j], '^\s*\*?\s*(Objet|Subject)\s*\*?\s*:\s*(.*)$')
            if ($mo.Success) { $objet = Get-ObjetNettoye $mo.Groups[2].Value; $fin = $j; break }
        }
        if ($fin -lt 0 -or -not $date) { continue }
        $entetes.Add([pscustomobject]@{ Debut = $i; Fin = $fin; De = $m.Groups[2].Value.Trim(); Date = $date; Objet = $objet })
        $i = $fin
    }
    $res = New-Object System.Collections.Generic.List[object]
    $premiere = if ($entetes.Count) { $entetes[0].Debut } else { $lignes.Count }
    $res.Add([pscustomobject]@{ De = $null; Date = $null; Objet = $null; Texte = ($lignes[0..([Math]::Max(0, $premiere - 1))] -join "`n") })
    for ($k = 0; $k -lt $entetes.Count; $k++) {
        $e = $entetes[$k]
        $finTexte = if ($k + 1 -lt $entetes.Count) { $entetes[$k + 1].Debut - 1 } else { $lignes.Count - 1 }
        $texte = if ($finTexte -gt $e.Fin) { $lignes[($e.Fin + 1)..$finTexte] -join "`n" } else { "" }
        $res.Add([pscustomobject]@{ De = $e.De; Date = $e.Date; Objet = $e.Objet; Texte = $texte })
    }
    return , $res
}

$RxSalutation = '^\s*(Bonjour|Bonsoir|Cher|Ch\u00e8re|Dear|Hello|Hi)\s+(?:(Madame|Monsieur|Mme\.?|M\.|Mr\.?|Mrs\.?|Ms\.?|Miss)\s+)?(.+?)\s*,?\s*$'

function Get-TexteModele {
    # Texte d'un mail envoye -> texte de l'etape : formule d'appel en variables, signature retiree
    param([string]$Texte, [string[]]$MotsSignature)
    $lignes = @(([string]$Texte -split "\n") | ForEach-Object { $_.TrimEnd() })
    while ($lignes.Count -and -not $lignes[0].Trim()) { $lignes = @($lignes | Select-Object -Skip 1) }
    if (-not $lignes.Count) { return "" }
    $m = [regex]::Match($lignes[0], $RxSalutation)
    if ($m.Success) { $lignes[0] = "$($m.Groups[1].Value) {{CIVILITE}} {{NOM}}," }
    # signature : premiere ligne courte contenant le nom de l'expediteur (apres la formule de politesse)
    $fin = $lignes.Count
    for ($i = 2; $i -lt $lignes.Count; $i++) {
        $l = $lignes[$i].Trim()
        if ($l -match '^_{5,}$') { $fin = $i; break }
        if ($l.Length -gt 0 -and $l.Length -lt 45 -and @($MotsSignature | Where-Object { $l -match ('(?i)\b' + [regex]::Escape($_) + '\b') }).Count) { $fin = $i; break }
    }
    $lignes = @($lignes[0..($fin - 1)])
    # puces Outlook ("*", tabulation, "\u2022", "\u00B7", "o") -> "- " (mise en forme de l'outil)
    $lignes = @($lignes | ForEach-Object { [regex]::Replace($_, '^\s*[\*\u2022\u00B7\u25AA\u2013o]\s+(?=\S)', '- ') })
    # lignes vides multiples -> une seule ; lignes vides de fin retirees
    $sortie = New-Object System.Collections.Generic.List[string]
    foreach ($l in $lignes) { if (-not $l.Trim() -and $sortie.Count -and -not $sortie[$sortie.Count - 1].Trim()) { continue }; $sortie.Add($l) }
    while ($sortie.Count -and -not $sortie[$sortie.Count - 1].Trim()) { $sortie.RemoveAt($sortie.Count - 1) }
    return ($sortie -join "`r`n")
}

Write-Host "Connexion a Outlook..."
try {
    $outlook = [System.Runtime.InteropServices.Marshal]::GetActiveObject("Outlook.Application")
} catch {
    throw "Outlook (classique) ne semble pas ouvert. Ouvre Outlook - PAS le 'nouveau Outlook' - puis relance."
}
$ns = $outlook.GetNamespace("MAPI")
$mesAdresses = Get-MesAdresses -Namespace $ns
$mesDomaines = @($mesAdresses | ForEach-Object { ($_ -split '@')[1] } | Select-Object -Unique)
$monNom = try { ([string]$ns.CurrentUser.Name).Trim().ToLower() } catch { "" }

# ---------------- Liste des campagnes de collegues reperees ----------------
if ($Lister) {
    # vague = meme collegue (meme domaine que l'utilisateur), meme motif d'objet, un seul destinataire
    # principal par mail, au moins 3 destinataires differents
    $groupes = @{}
    foreach ($l in (Get-TableReception $ns)) {
        if (-not $l.Expediteur.Contains("@") -or $mesAdresses -contains $l.Expediteur) { continue }
        if ($mesDomaines -notcontains ($l.Expediteur -split '@')[1]) { continue }
        if (-not $l.A -or $l.A.Contains(";") -or $l.A.Trim().ToLower() -eq $monNom -or $mesAdresses -contains $l.A.Trim().ToLower()) { continue }
        $cle = Get-CleMotif $l.Objet
        if ($cle.Length -lt 4) { continue }
        $k = "$($l.Expediteur)|$cle"
        if (-not $groupes.ContainsKey($k)) {
            $groupes[$k] = [pscustomobject]@{ Expediteur = $l.Expediteur; NomExpediteur = $l.NomExpediteur; Cle = $cle; Objets = @{}; Destinataires = @{}; Premier = $l.Recu; Dernier = $l.Recu }
        }
        $g = $groupes[$k]
        $g.Destinataires[$l.A.Trim().ToLower()] = $true
        $o = Get-ObjetNettoye $l.Objet
        $g.Objets[$o] = 1 + [int]$g.Objets[$o]
        if ($l.Recu -lt $g.Premier) { $g.Premier = $l.Recu }
        if ($l.Recu -gt $g.Dernier) { $g.Dernier = $l.Recu }
    }
    $versObjet = {
        param($g)
        $exemple = ($g.Objets.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        $motifLisible = $exemple
        do { $avant = $motifLisible; $motifLisible = $motifLisible -replace '^(?i)\s*(re|tr|fw|fwd|aw|wg|rep)\s*:\s*', '' -replace '^\s*\[[^\]]*\]\s*', '' } while ($motifLisible -ne $avant)
        [pscustomobject]@{
            Expediteur = $g.Expediteur; NomExpediteur = $g.NomExpediteur; Cle = $g.Cle
            Motif = ($motifLisible -replace '\s+', ' ').Trim(); Exemple = $exemple
            NbContacts = $g.Destinataires.Count
            Premier = ([datetime]$g.Premier).ToString("yyyy-MM-dd"); Dernier = ([datetime]$g.Dernier).ToString("yyyy-MM-dd")
        }
    }
    # variantes : petits groupes du meme collegue envoyes dans les memes jours (ex. version anglaise de la
    # vague, objet different), proposees en plus de la campagne principale : a un jour pres, et avec au moins
    # un mot significatif en commun avec l'objet principal ("IAM", "DSI"...)
    $mots = { param($cle) @(($cle -split "[^a-z0-9]+") | Where-Object { $_.Length -ge 3 -and $_ -notin @("wavestone", "pour", "des", "les", "and", "the", "for", "avec") }) }
    $principaux = @($groupes.Values | Where-Object { $_.Destinataires.Count -ge 3 })
    $liste = @($principaux | Sort-Object Dernier -Descending | ForEach-Object {
        $p = $_
        $c = & $versObjet $p
        $motsP = & $mots $c.Motif.ToLower()   # objet lisible : la cle n'a plus d'espaces
        $variantes = @($groupes.Values | Where-Object {
            $_.Expediteur -eq $p.Expediteur -and $_.Destinataires.Count -lt 3 -and
            $_.Dernier -ge ([datetime]$p.Premier).Date.AddDays(-1) -and $_.Premier -lt ([datetime]$p.Dernier).Date.AddDays(2) -and
            @(& $mots (& $versObjet $_).Motif.ToLower() | Where-Object { $motsP -contains $_ }).Count -gt 0
        } | Sort-Object Premier | ForEach-Object { & $versObjet $_ })
        $c | Add-Member -NotePropertyName Variantes -NotePropertyValue $variantes
        $c
    })
    $json = ConvertTo-Json -InputObject @{ Campagnes = $liste } -Depth 6
    if ($JsonPath) { [IO.File]::WriteAllText($JsonPath, $json, (New-Object System.Text.UTF8Encoding $false)) } else { $json }
    return
}

# ---------------- Import d'une campagne ----------------
if (-not $Expediteur -or -not $Motif -or -not $Dossier -or -not $Modele) { throw "Parametres manquants : -Expediteur, -Motif, -Dossier et -Modele sont obligatoires (ou -Lister)." }
if (Test-Path $Dossier) { throw "Une campagne porte deja ce nom." }
if (-not (Test-Path $Modele)) { throw "Modele de campagne introuvable : $Modele" }
$Expediteur = $Expediteur.Trim().ToLower()

Write-Host "Recherche des mails de $Expediteur..."
$parContact = @{}
$nomExpediteur = $null
foreach ($l in (Get-TableReception $ns)) {
    if ($l.Expediteur -ne $Expediteur -or (Get-CleMotif $l.Objet) -notin $Motif) { continue }
    try { $item = $ns.GetItemFromID($l.EntryID, $l.Store) } catch { continue }
    if ($item.Class -ne 43) { continue }
    if (-not $nomExpediteur) { $nomExpediteur = [string]$item.SenderName }
    $principaux = @(foreach ($r in $item.Recipients) { if ($r.Type -eq 1) { Get-AdresseSmtp $r } }) |
        Where-Object { $_ -and $_ -ne $Expediteur -and $mesAdresses -notcontains $_ }
    if (@($principaux).Count -ne 1) { Write-Host "Mail ignore (plusieurs destinataires ou aucun) : $(Get-ObjetNettoye $item.Subject)" -ForegroundColor Yellow; continue }
    $email = @($principaux)[0]
    if (-not $email.Contains("@")) { Write-Host "Mail ignore (adresse illisible '$email') : $(Get-ObjetNettoye $item.Subject)" -ForegroundColor Yellow; continue }
    if (-not $parContact.ContainsKey($email) -or $item.SentOn -gt $parContact[$email].SentOn) { $parContact[$email] = $item }
}
if ($parContact.Count -eq 0) { throw "Aucun mail de cette campagne trouve dans ta boite (Boite de reception et sous-dossiers, $Jours derniers jours)." }
Write-Host "$($parContact.Count) prospect(s) trouve(s). Reconstitution des fils..."

# mots reconnaissant la signature du collegue (nom, prenom) et l'en-tete de ses mails cites
$motsSignature = @(([string]$nomExpediteur -split '[\s,]+') | Where-Object { $_.Length -ge 3 })
$contacts = New-Object System.Collections.Generic.List[object]
$historique = [ordered]@{}
$textesParEtape = @{}
$objetsParEtape = @{}
foreach ($email in ($parContact.Keys | Sort-Object)) {
    $item = $parContact[$email]
    $fil = Split-Fil ([string]$item.Body)
    # etapes : mails du collegue cites dans le fil (du plus ancien au plus recent), puis le mail recu lui-meme.
    # Un message d'une autre personne dans le fil (le prospect a repondu au collegue) arrete la sequence : les
    # mails suivants du collegue sont une conversation, pas des relances ; la date de reponse est memorisee.
    $etapes = New-Object System.Collections.Generic.List[object]
    $reponse = $null
    for ($k = $fil.Count - 1; $k -ge 1 -and -not $reponse; $k--) {
        $m = $fil[$k]
        $deLui = $m.De -match [regex]::Escape($Expediteur) -or ($nomExpediteur -and $m.De -match [regex]::Escape($nomExpediteur))
        if (-not $deLui) { $reponse = $m; break }
        if (@($etapes | Where-Object { $_.Date -eq $m.Date }).Count) { continue }
        $etapes.Add([pscustomobject]@{ Date = $m.Date; Objet = $m.Objet; Texte = $m.Texte })
    }
    if ($reponse) {
        Write-Host "[$email] a repondu le $($reponse.Date.ToString('dd/MM/yyyy')) ('$($reponse.De)') : contact marque 'a repondu', pas de relance." -ForegroundColor Yellow
    } else {
        $etapes.Add([pscustomobject]@{ Date = $item.SentOn; Objet = (Get-ObjetNettoye $item.Subject); Texte = $fil[0].Texte })
    }
    if ($etapes.Count -eq 0) { Write-Host "[$email] aucun mail de la campagne reconnu dans le fil - ignore." -ForegroundColor Yellow; continue }
    if ($etapes.Count -gt 4) {
        Write-Host "[$email] $($etapes.Count) mails dans le fil : seuls les 4 derniers sont repris (l'outil gere 4 etapes)." -ForegroundColor Yellow
        $etapes = @($etapes | Select-Object -Last 4)
    }

    # entreprise : "[ENTREPRISE / Wavestone]" au debut de l'objet du premier mail
    # ("[GROUPE LACTALIS [FR] / Wavestone ]" : tout ce qui precede le "/")
    $me = [regex]::Match($etapes[0].Objet, '^(?i)\s*(?:(?:re|tr|fw|fwd)\s*:\s*)*\[\s*([^/]+?)\s*/')
    $entreprise = if ($me.Success) { $me.Groups[1].Value } else { "" }
    # civilite et nom : formule d'appel du dernier mail de la sequence ("Bonjour Monsieur SCHIPPER,")
    $civilite = ""; $nom = ""; $prenom = ""
    $premiereLigne = @(([string]$etapes[$etapes.Count - 1].Texte -split "\n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($premiereLigne) {
        $ms = [regex]::Match($premiereLigne[0], $RxSalutation)
        if ($ms.Success) { $civilite = $ms.Groups[2].Value; $nom = $ms.Groups[3].Value.Trim() }
    }
    if (-not $nom) { foreach ($r in $item.Recipients) { if ((Get-AdresseSmtp $r) -eq $email -and ([string]$r.Name) -notmatch '@') { $nom = [string]$r.Name } } }
    # prenom deduit de l'adresse "prenom.nom@" si la 2e partie correspond au nom
    $parties = @((($email -split '@')[0]) -split '[._]')
    if ($nom -and $parties.Count -ge 2 -and $parties[0].Length -ge 3) {
        $cleNom = (ConvertTo-CleObjet $nom) -replace '[\s''-]', ''
        if (@($parties | Select-Object -Skip 1 | Where-Object { ((ConvertTo-CleObjet $_) -replace '[\s''-]', '') -eq $cleNom }).Count) {
            $prenom = (($parties[0] -split '-') | ForEach-Object { if ($_) { $_.Substring(0, 1).ToUpper() + $_.Substring(1) } }) -join '-'
        }
    }

    $ligne = [ordered]@{ Civilite = $civilite; Prenom = $prenom; Nom = $nom; Entreprise = $entreprise; Telephone = ""; Email = $email; CC = "" }
    $hist = [ordered]@{}
    for ($n = 1; $n -le 4; $n++) {
        $objet = ""
        if ($n -le $etapes.Count) {
            $e = $etapes[$n - 1]
            $objet = $e.Objet
            # entreprise remplacee par sa variable : l'objet se relit a l'identique, et les objets communs s'en deduisent
            if ($entreprise) { $objet = $objet.Replace("[$entreprise", "[{{ENTREPRISE}}").Replace("[ $entreprise", "[ {{ENTREPRISE}}") }
            $hist["$n"] = $e.Date.ToString("s")
            $t = Get-TexteModele -Texte $e.Texte -MotsSignature $motsSignature
            if (-not $textesParEtape.ContainsKey($n)) { $textesParEtape[$n] = @{} }
            if ($t) { $textesParEtape[$n][$t] = 1 + [int]$textesParEtape[$n][$t] }
            if (-not $objetsParEtape.ContainsKey($n)) { $objetsParEtape[$n] = @{} }
            $objetsParEtape[$n][$objet] = 1 + [int]$objetsParEtape[$n][$objet]
        }
        $ligne["Sujet$n"] = $objet
    }
    if ($reponse) { $hist["Reponse"] = $reponse.Date.ToString("s") }
    $contacts.Add([pscustomobject]$ligne)
    $historique[$email] = $hist
    Write-Host ("[{0}] {1} {2} ({3}) : {4} mail(s) deja envoye(s), dernier le {5}" -f $email, $civilite, $nom, $entreprise, $etapes.Count, $etapes[$etapes.Count - 1].Date.ToString("dd/MM/yyyy"))
}

# ---------------- Ecriture de la campagne ----------------
$tmp = "$Dossier.import-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
Copy-Item $Modele $tmp -Recurse
try {
    $utf8Bom = New-Object System.Text.UTF8Encoding $true
    $colonnes = @("Civilite", "Prenom", "Nom", "Entreprise", "Telephone", "Email", "CC", "Sujet1", "Sujet2", "Sujet3", "Sujet4")
    $champ = { param($v) $v = ([string]$v) -replace "[\r\n]+", " "; if ($v -match '[;"]') { '"' + ($v -replace '"', '""') + '"' } else { $v } }
    $lignes = @(($colonnes -join ';'))
    foreach ($c in ($contacts | Sort-Object Entreprise, Nom)) { $lignes += (($colonnes | ForEach-Object { & $champ $c.$_ }) -join ';') }
    [IO.File]::WriteAllText((Join-Path $tmp "contacts.csv"), (($lignes -join "`r`n") + "`r`n"), $utf8Bom)

    $objets = @(1..4 | ForEach-Object {
        if ($objetsParEtape.ContainsKey($_)) { ($objetsParEtape[$_].GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key } else { $null }
    })
    $parametres = [ordered]@{
        Cc = $Expediteur
        Expediteurs = @($Expediteur)
        Objets = $objets
        Reprise = [ordered]@{ De = $Expediteur; Nom = $nomExpediteur; Le = (Get-Date).ToString("dd/MM/yyyy") }
    }
    [IO.File]::WriteAllText((Join-Path $tmp "parametres.json"), ([pscustomobject]$parametres | ConvertTo-Json -Depth 4), $utf8Bom)
    [IO.File]::WriteAllText((Join-Path $tmp "historique.json"), ([pscustomobject]$historique | ConvertTo-Json -Depth 4), $utf8Bom)

    foreach ($n in $textesParEtape.Keys) {
        $t = ($textesParEtape[$n].GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        if ($t) { [IO.File]::WriteAllText((Join-Path $tmp "Textes\Mail$n.txt"), $t, $utf8Bom) }
    }
    Rename-Item -LiteralPath $tmp -NewName (Split-Path $Dossier -Leaf)
} catch {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    throw
}

$parNb = $contacts | ForEach-Object { @($historique[$_.Email].Keys | Where-Object { $_ -match "^[1-4]$" }).Count } | Group-Object -NoElement | Sort-Object Name
foreach ($g in $parNb) { Write-Host ("{0} contact(s) : Mail1 a Mail{1} deja envoyes" -f $g.Count, $g.Name) }
Write-Host "Campagne creee : $(Split-Path $Dossier -Leaf) ($($contacts.Count) contacts). $nomExpediteur est en copie des prochains mails ; redige l'objet et le texte des etapes suivantes dans l'onglet Textes."
