export type Code = "repondu" | "brouillon" | "afaire" | "relance" | "attente" | "termine" | "clos"

export type Contact = {
  Civilite: string
  Prenom?: string
  Nom: string
  Entreprise: string
  Email: string
  Mail1: string
  Mail2: string
  Mail3: string
  Mail4: string
  NbEtapes: number
  /** Relance suivante pas encore rédigée : aucun objet dans la campagne pour cette étape */
  ARediger?: boolean
  Action: string
  Code: Code
  /** Date de la réponse (jj/mm/aaaa) si le contact a répondu */
  DateReponse?: string
  /** Date à partir de laquelle la relance suivante est possible */
  RelancePossibleLe?: string
  /** Jours écoulés depuis le dernier envoi */
  JoursDepuisEnvoi?: number | null
  /** Issue renseignée par le commercial (contact clos) : rdv, pas_interesse... */
  Issue?: string
  IssueNote?: string
  IssueLe?: string
  /** Étapes pour lesquelles ce contact a un texte personnalisé */
  TextesPerso?: number[]
}

export type EtatTexte = "pret" | "a_completer" | "absent"

export type Campagne = {
  Nom: string
  /** Délai minimal (jours) entre deux mails, réglable par campagne */
  DelaiRelance: number
  /** Adresses mises en copie de tous les mails de la campagne (« a@x.fr; b@y.fr »), vide si aucune */
  Cc?: string
  Textes: { Etape: number; Etat: EtatTexte }[]
  Contacts: Contact[]
}

export type Suivi = { GenereLe: string; Campagnes: Campagne[] }

// L'en-tete X-Prospection est exige par le serveur local (protection contre les appels d'autres sites)
const entetes = { "X-Prospection": "1", "Content-Type": "application/json" }

/** Après une mise à jour, le serveur redémarre : on attend qu'il réponde puis on recharge la page */
let rechargementPrevu = false
function rechargerApresRedemarrage() {
  if (rechargementPrevu) return
  rechargementPrevu = true
  const essayer = async () => {
    try {
      const r = await fetch("/api/version?local=1", { headers: entetes })
      if (r.ok) return window.location.reload()
    } catch {
      /* serveur pas encore prêt */
    }
    setTimeout(essayer, 2000)
  }
  setTimeout(essayer, 3000)
}

async function lire<T>(r: Response): Promise<T> {
  const data = await r.json().catch(() => ({}))
  if (!r.ok) {
    let message: string = data.erreur ?? `Erreur ${r.status}`
    if (data.redemarrage) {
      // le serveur a détecté une nouvelle version de ses scripts et redémarre
      message = "L'outil vient d'être mis à jour : l'interface redémarre, la page va se recharger…"
      rechargerApresRedemarrage()
    } else if (r.status === 404 && data.erreur === "Route inconnue.") {
      // ancien serveur (sans redémarrage automatique) face à une page plus récente
      message = "L'interface a été mise à jour mais tourne encore avec l'ancienne version : ferme la fenêtre noire et relance Interface.bat."
    }
    const e = new Error(message) as Error & { journal?: string }
    e.journal = data.journal
    throw e
  }
  return data as T
}

const tableau = <T,>(v: T[] | T | null | undefined): T[] => (Array.isArray(v) ? v : v ? [v] : [])

export async function chargerSuivi(): Promise<Suivi> {
  const s = await lire<Suivi>(await fetch("/api/suivi", { headers: entetes }))
  return {
    ...s,
    Campagnes: tableau(s.Campagnes).map((c) => ({ ...c, Textes: tableau(c.Textes), Contacts: tableau(c.Contacts) })),
  }
}

/** Un mail type de la bibliothèque : exemple réellement envoyé pour une campagne et une étape */
export type MailType = {
  Campagne: string
  Etape: number
  /** Objet de la campagne, avec ses variables ({{ENTREPRISE}}…) */
  Objet: string
  /** Objet tel qu'il est parti */
  ObjetEnvoye: string
  /** Texte réellement envoyé, sans signature, noms remis en variables */
  Texte: string
  EnvoyeLe: string
  Destinataire: string
  NbEnvois: number
  Personnalise: boolean
}

export async function chargerBibliotheque(): Promise<{ GenereLe: string; Mails: MailType[] }> {
  const r = await lire<{ GenereLe: string; Mails: MailType[] | MailType | null }>(await fetch("/api/bibliotheque", { headers: entetes }))
  return { ...r, Mails: tableau(r.Mails) }
}

export async function genererBrouillons(campagne: string, etape: number) {
  return lire<{ ok: boolean; journal: string }>(
    await fetch("/api/generer", { method: "POST", headers: entetes, body: JSON.stringify({ campagne, etape }) }),
  )
}

/** Etape du prochain mail pour ce contact (1 a 4), d'apres les dates d'envoi */
export function etapeSuivante(c: Contact): number {
  let derniere = 0
  ;[c.Mail1, c.Mail2, c.Mail3, c.Mail4].forEach((d, i) => d && (derniere = i + 1))
  return derniere + 1
}

export async function ouvrirDossier(campagne: string) {
  return lire<{ ok: boolean }>(
    await fetch("/api/ouvrir", { method: "POST", headers: entetes, body: JSON.stringify({ campagne }) }),
  )
}

export type LigneContact = Record<string, string>
/** Texte propre à un contact pour une étape : remplace le texte commun pour lui seul */
export type TextePersonnalise = { email: string; etape: number; contenu: string }
export type Fichiers = {
  colonnes: string[]
  contacts: LigneContact[]
  textes: { etape: number; contenu: string }[]
  personnalises: TextePersonnalise[]
  /** Objets communs des 4 étapes (parametres.json) ; absents pour une ancienne campagne */
  objets?: (string | null)[] | null
}

export async function chargerFichiers(campagne: string): Promise<Fichiers> {
  const f = await lire<Fichiers>(
    await fetch("/api/fichiers", { method: "POST", headers: entetes, body: JSON.stringify({ campagne }) }),
  )
  return { colonnes: tableau(f.colonnes), contacts: tableau(f.contacts), textes: tableau(f.textes), personnalises: tableau(f.personnalises), objets: f.objets ? tableau(f.objets) : null }
}

/** Adresse e-mail corrigée sur un contact : ses textes personnalisés et son issue la suivent */
export type Renommage = { ancien: string; nouveau: string }

export async function enregistrerContacts(campagne: string, colonnes: string[], contacts: LigneContact[], renommages: Renommage[] = []) {
  return lire<{ ok: boolean; nb: number }>(
    await fetch("/api/contacts", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, colonnes, contacts, renommages }) }),
  )
}

/** Enregistre le texte commun d'une étape, ou (email) le texte personnalisé d'un contact ; texte personnalisé vide = retour au texte commun */
export async function enregistrerTexte(campagne: string, etape: number, contenu: string, email?: string) {
  return lire<{ ok: boolean }>(
    await fetch("/api/texte", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, etape, contenu, email }) }),
  )
}

export async function creerCampagne(nom: string) {
  return lire<{ ok: boolean; nom: string }>(
    await fetch("/api/campagnes", { method: "POST", headers: entetes, body: JSON.stringify({ nom }) }),
  )
}


/** Vague de mails d'un collègue reçue en copie (même objet, un prospect par mail) : campagne à reprendre */
export type CampagneRecue = {
  Expediteur: string
  NomExpediteur: string
  /** Clé de l'objet commun (minuscules, sans accents), transmise telle quelle à l'import */
  Cle: string
  /** Objet commun lisible, sans « RE: » ni « [Entreprise / …] » */
  Motif: string
  Exemple: string
  NbContacts: number
  /** Dates de réception (aaaa-mm-jj) du premier et du dernier mail reçu */
  Premier: string
  Dernier: string
  /** Petits groupes du même collègue, mêmes jours, objet proche (ex. version anglaise) */
  Variantes?: CampagneRecue[]
}

export async function chargerCampagnesRecues(): Promise<CampagneRecue[]> {
  const r = await lire<{ Campagnes: CampagneRecue[] | CampagneRecue | null }>(await fetch("/api/reprise", { headers: entetes }))
  return tableau(r.Campagnes).map((c) => ({ ...c, Variantes: tableau(c.Variantes) }))
}

/** Crée une campagne à partir des mails d'un collègue reçus en copie (un ou plusieurs objets) */
export async function reprendreCampagne(nom: string, expediteur: string, motifs: string[]) {
  return lire<{ ok: boolean; nom: string; journal: string }>(
    await fetch("/api/reprise", { method: "POST", headers: entetes, body: JSON.stringify({ nom, expediteur, motifs }) }),
  )
}

/** Renomme une campagne (dossier "AAAA-MM Titre") */
export async function renommerCampagne(campagne: string, nom: string) {
  return lire<{ ok: boolean; nom: string }>(
    await fetch("/api/campagnes/renommer", { method: "POST", headers: entetes, body: JSON.stringify({ campagne, nom }) }),
  )
}

/** Déplace des contacts (par adresse) d'une campagne à une autre */
export async function deplacerContacts(source: string, cible: string, emails: string[]) {
  return lire<{ ok: boolean; nb: number }>(
    await fetch("/api/contacts/deplacer", { method: "POST", headers: entetes, body: JSON.stringify({ source, cible, emails }) }),
  )
}

export async function enregistrerDelai(campagne: string, delaiRelanceJours: number) {
  return lire<{ ok: boolean }>(
    await fetch("/api/parametres", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, delaiRelanceJours }) }),
  )
}

/** Adresses mises en copie de tous les mails de la campagne (texte vide = personne) */
export async function enregistrerCc(campagne: string, cc: string) {
  return lire<{ ok: boolean }>(
    await fetch("/api/parametres", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, cc }) }),
  )
}

/** Affiche le dossier Brouillons dans Outlook */
export async function ouvrirBrouillonsOutlook() {
  return lire<{ ok: boolean }>(await fetch("/api/outlook-brouillons", { method: "POST", headers: entetes }))
}

/** Renseigne (ou efface, issue vide) l'issue d'un contact */
export async function enregistrerIssue(campagne: string, email: string, issue: string, note = "") {
  return lire<{ ok: boolean }>(
    await fetch("/api/issue", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, email, issue, note }) }),
  )
}

/** Ouvre dans Outlook le dernier mail reçu de ce contact */
export async function ouvrirReponseOutlook(email: string) {
  return lire<{ ok: boolean }>(await fetch("/api/outlook-reponse", { method: "POST", headers: entetes, body: JSON.stringify({ email }) }))
}

export type InfosVersion = {
  installee: { version: string; date: string } | null
  publiee: { version: string; date: string } | null
  aJour: boolean | null
  release: { nom: string; notes: string; url: string; date: string } | null
  dossier: string
  /** Identifiant du démarrage du serveur : change quand le serveur redémarre */
  instance?: string
  /** Jeton GitLab : absent (jamais saisi), refuse (expiré ou révoqué), ok, ou null (non vérifié, GitLab injoignable) */
  jeton?: "absent" | "refuse" | "ok" | null
}

/** Version installée et dernière version publiée (null si GitLab injoignable ou sans jeton). locale : sans interroger GitLab */
export async function chargerVersion(locale = false): Promise<InfosVersion> {
  return lire<InfosVersion>(await fetch(locale ? "/api/version?local=1" : "/api/version", { headers: entetes }))
}

/** Vérifie le jeton GitLab personnel auprès de GitLab puis l'enregistre (chiffré pour ce compte Windows) */
export async function enregistrerJeton(jeton: string) {
  return lire<{ ok: boolean }>(await fetch("/api/jeton", { method: "POST", headers: entetes, body: JSON.stringify({ jeton }) }))
}

/** Lance la mise à jour : le serveur s'arrête, l'installeur tourne, puis l'interface redémarre */
export async function lancerMiseAJour() {
  return lire<{ ok: boolean }>(await fetch("/api/mettre-a-jour", { method: "POST", headers: entetes }))
}

/**
 * Objet d'une étape pour les contacts donnés (colonne SujetN de leurs lignes dans contacts.csv).
 * commun : c'est aussi le nouvel objet commun de l'étape (mémorisé dans parametres.json).
 */
export async function enregistrerObjet(campagne: string, emails: string[], etape: number, objet: string, commun = false) {
  return lire<{ ok: boolean; nb: number }>(
    await fetch("/api/objet", { method: "PUT", headers: entetes, body: JSON.stringify({ campagne, emails, etape, objet, commun }) }),
  )
}

/** Signe de vie : tant que la page est ouverte, le serveur ne s'arrête pas tout seul (mode application) */
export async function ping() {
  return lire<{ ok: boolean }>(await fetch("/api/ping", { headers: entetes }))
}
