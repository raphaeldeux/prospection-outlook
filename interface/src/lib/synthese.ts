// Synthèse d'une campagne en image PNG (à coller dans un mail, Teams, un support) : chiffres clés, mails
// envoyés par étape, où en sont les contacts, liste des contacts. Dessinée directement sur un canvas (pas de
// dépendance) à partir des données du suivi déjà chargées : rien n'est relu dans Outlook.
import type { Campagne, Contact } from "@/lib/api"
import { lireNomCampagne } from "@/lib/campagne"
import { issues, libelleIssue, type Issue } from "@/lib/issues"
import { statuts } from "@/StatutBadge"

const LARGEUR = 1200
const MARGE = 48
const ECHELLE = 2 // image nette sur les écrans haute densité et une fois collée dans un document
const MAX_LIGNES = 40

const couleurs = {
  fond: "#ffffff",
  texte: "#191919",
  texte2: "#666666",
  trait: "#e6e6e6",
  piste: "#efefef",
  barre: "#257de0", // une seule série par graphique : une seule teinte
  tuile: "#fafafa",
}
const police = `"Geist Variable", "Segoe UI", system-ui, sans-serif`

export type LigneSynthese = { libelle: string; valeur: number }

/** Chiffres de la synthèse (séparés du dessin : testables et réutilisables) */
export function calculerSynthese(c: Campagne) {
  const contacts = c.Contacts
  const total = contacts.length
  const contactes = contacts.filter((x) => x.Mail1).length
  const reponses = contacts.filter((x) => x.DateReponse).length
  const rdv = contacts.filter((x) => x.Code === "clos" && x.Issue === "rdv").length
  const etapes = [1, 2, 3, 4]
    .map((n) => ({ n, envoyes: contacts.filter((x) => x[`Mail${n}` as "Mail1"]).length, prevus: contacts.filter((x) => x.NbEtapes >= n).length }))
    .filter((e) => e.prevus > 0 || e.envoyes > 0)
  // où en sont les contacts : issues des contacts clos (ordre de lib/issues), puis les contacts en cours
  const situation: LigneSynthese[] = []
  for (const cle of Object.keys(issues) as Issue[]) {
    const v = contacts.filter((x) => x.Code === "clos" && x.Issue === cle).length
    if (v) situation.push({ libelle: issues[cle].libelle, valeur: v })
  }
  const closAutres = contacts.filter((x) => x.Code === "clos" && !(x.Issue && x.Issue in issues)).length
  if (closAutres) situation.push({ libelle: "Clos (autre)", valeur: closAutres })
  const enCours: [string, (x: Contact) => boolean][] = [
    ["Réponse à traiter", (x) => x.Code === "repondu"],
    ["Séquence en cours", (x) => ["attente", "relance", "brouillon"].includes(x.Code)],
    ["Pas encore contacté", (x) => x.Code === "afaire"],
    ["Séquence terminée sans réponse", (x) => x.Code === "termine"],
  ]
  for (const [libelle, f] of enCours) {
    const v = contacts.filter(f).length
    if (v) situation.push({ libelle, valeur: v })
  }
  return { total, contactes, reponses, rdv, etapes, situation }
}

function dernierMail(x: Contact) {
  for (let n = 4; n >= 1; n--) {
    const d = x[`Mail${n}` as "Mail1"]
    if (d) return `Mail ${n} · ${d.slice(0, 5)}`
  }
  return "—"
}

function statut(x: Contact) {
  if (x.Code === "clos") return libelleIssue(x.Issue) || "Clos"
  return (statuts[x.Code] ?? statuts.attente).libelle
}

const pourcent = (a: number, b: number) => (b ? `${Math.round((a / b) * 100)} %` : "—")

/** Dessine la synthèse et renvoie le canvas */
export async function dessinerSynthese(c: Campagne, genereLe: string): Promise<HTMLCanvasElement> {
  await document.fonts?.ready
  const s = calculerSynthese(c)
  const nom = lireNomCampagne(c.Nom)
  const lignes = c.Contacts.slice(0, MAX_LIGNES)
  const reste = c.Contacts.length - lignes.length

  // hauteurs des blocs (calculées avant de dessiner : la hauteur de l'image en dépend)
  const hEntete = 118
  const hTuiles = 112
  const hLigneBarre = 34
  const hTitre = 44
  const hEtapes = hTitre + s.etapes.length * hLigneBarre
  const hSituation = hTitre + s.situation.length * hLigneBarre
  const hLigneTable = 28
  const hTable = hTitre + 30 + lignes.length * hLigneTable + (reste > 0 ? hLigneTable : 0)
  const hauteur = MARGE + hEntete + hTuiles + 36 + Math.max(hEtapes, hSituation) + 32 + hTable + 56 + MARGE

  const canvas = document.createElement("canvas")
  canvas.width = LARGEUR * ECHELLE
  canvas.height = hauteur * ECHELLE
  const g = canvas.getContext("2d")!
  g.scale(ECHELLE, ECHELLE)
  g.fillStyle = couleurs.fond
  g.fillRect(0, 0, LARGEUR, hauteur)
  g.textBaseline = "alphabetic"

  const texte = (t: string, x: number, y: number, taille: number, opts: { gras?: boolean; couleur?: string; align?: CanvasTextAlign; max?: number } = {}) => {
    g.font = `${opts.gras ? 600 : 400} ${taille}px ${police}`
    g.fillStyle = opts.couleur ?? couleurs.texte
    g.textAlign = opts.align ?? "left"
    let v = t
    if (opts.max && g.measureText(v).width > opts.max) {
      while (v.length > 1 && g.measureText(v + "…").width > opts.max) v = v.slice(0, -1)
      v = v.trimEnd() + "…"
    }
    g.fillText(v, x, y)
  }
  const rect = (x: number, y: number, w: number, h: number, r: number, couleur: string, trait?: string) => {
    g.beginPath()
    g.roundRect(x, y, w, h, r)
    g.fillStyle = couleur
    g.fill()
    if (trait) {
      g.strokeStyle = trait
      g.lineWidth = 1
      g.stroke()
    }
  }
  const largeurUtile = LARGEUR - 2 * MARGE
  let y = MARGE

  // en-tête
  texte("SYNTHÈSE DE CAMPAGNE", MARGE, y + 14, 13, { couleur: couleurs.texte2, gras: true })
  texte(nom.titre, MARGE, y + 54, 32, { gras: true, max: largeurUtile })
  texte([nom.date, genereLe && `situation au ${genereLe}`].filter(Boolean).join("  ·  "), MARGE, y + 84, 15, { couleur: couleurs.texte2 })
  y += hEntete

  // chiffres clés
  const tuiles: [string, string, string][] = [
    ["Contacts", String(s.total), ""],
    ["Contactés", String(s.contactes), `${pourcent(s.contactes, s.total)} des contacts`],
    ["Réponses", String(s.reponses), `${pourcent(s.reponses, s.contactes)} des contactés`],
    ["RDV obtenus", String(s.rdv), `${pourcent(s.rdv, s.contactes)} des contactés`],
  ]
  const ecart = 16
  const lTuile = (largeurUtile - ecart * (tuiles.length - 1)) / tuiles.length
  tuiles.forEach(([libelle, valeur, sous], i) => {
    const x = MARGE + i * (lTuile + ecart)
    rect(x, y, lTuile, hTuiles - 16, 12, couleurs.tuile, couleurs.trait)
    texte(libelle, x + 20, y + 30, 14, { couleur: couleurs.texte2 })
    texte(valeur, x + 20, y + 70, 34, { gras: true })
    if (sous) texte(sous, x + lTuile - 20, y + 70, 13, { couleur: couleurs.texte2, align: "right" })
  })
  y += hTuiles + 36

  // deux graphiques côte à côte : barres horizontales, une teinte, valeurs écrites en texte
  const lColonne = (largeurUtile - 48) / 2
  const barres = (x0: number, titre: string, donnees: { libelle: string; valeur: number; sur: number; etiquette: string }[]) => {
    texte(titre, x0, y + 18, 17, { gras: true })
    const lLibelle = 210
    const lValeur = 70
    const lPiste = lColonne - lLibelle - lValeur
    donnees.forEach((d, i) => {
      const yl = y + hTitre + i * hLigneBarre
      texte(d.libelle, x0, yl + 15, 14, { max: lLibelle - 12 })
      rect(x0 + lLibelle, yl + 3, lPiste, 14, 4, couleurs.piste)
      const w = d.sur ? Math.max(d.valeur ? 6 : 0, (lPiste * d.valeur) / d.sur) : 0
      if (w) rect(x0 + lLibelle, yl + 3, w, 14, 4, couleurs.barre)
      texte(d.etiquette, x0 + lColonne, yl + 15, 14, { gras: true, align: "right" })
    })
  }
  barres(MARGE, "Mails envoyés par étape", s.etapes.map((e) => ({ libelle: e.n === 1 ? "Mail 1" : `Mail ${e.n} (relance ${e.n - 1})`, valeur: e.envoyes, sur: s.total, etiquette: `${e.envoyes} / ${s.total}` })))
  barres(MARGE + lColonne + 48, "Où en sont les contacts", s.situation.map((l) => ({ ...l, sur: s.total, etiquette: String(l.valeur) })))
  y += Math.max(hEtapes, hSituation) + 32

  // liste des contacts
  texte("Contacts", MARGE, y + 18, 17, { gras: true })
  y += hTitre
  const colonnes: [string, number][] = [["Nom", 0], ["Entreprise", 330], ["Dernier mail envoyé", 560], ["Statut", 780]]
  colonnes.forEach(([t, x]) => texte(t, MARGE + x, y + 14, 13, { couleur: couleurs.texte2, gras: true }))
  y += 22
  g.fillStyle = couleurs.trait
  g.fillRect(MARGE, y, largeurUtile, 1)
  y += 8
  lignes.forEach((x) => {
    const nomComplet = [x.Civilite === "Madame" ? "Mme" : x.Civilite === "Monsieur" ? "M." : "", x.Prenom, x.Nom].filter(Boolean).join(" ")
    texte(nomComplet || x.Email, MARGE, y + 18, 14, { max: 320 })
    texte(x.Entreprise || "", MARGE + 330, y + 18, 14, { max: 220, couleur: couleurs.texte2 })
    texte(dernierMail(x), MARGE + 560, y + 18, 14, { couleur: couleurs.texte2 })
    texte(statut(x), MARGE + 780, y + 18, 14, { max: largeurUtile - 780, gras: x.Code === "clos" && x.Issue === "rdv" })
    y += hLigneTable
  })
  if (reste > 0) {
    texte(`… et ${reste} autre${reste > 1 ? "s" : ""} contact${reste > 1 ? "s" : ""}`, MARGE, y + 18, 14, { couleur: couleurs.texte2 })
    y += hLigneTable
  }

  // pied
  g.fillStyle = couleurs.trait
  g.fillRect(MARGE, hauteur - MARGE - 30, largeurUtile, 1)
  texte("Prospection Outlook", MARGE, hauteur - MARGE, 12, { couleur: couleurs.texte2 })
  texte(`Généré le ${new Date().toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}`, LARGEUR - MARGE, hauteur - MARGE, 12, { couleur: couleurs.texte2, align: "right" })
  return canvas
}

const enBlob = (canvas: HTMLCanvasElement) =>
  new Promise<Blob>((ok, ko) => canvas.toBlob((b) => (b ? ok(b) : ko(new Error("Image impossible à créer"))), "image/png"))

/**
 * Crée l'image : téléchargée (dossier Téléchargements) et copiée dans le presse-papiers, pour la coller
 * directement dans un mail ou Teams. Renvoie si la copie a réussi (le navigateur peut la refuser).
 */
export async function exporterSynthese(c: Campagne, genereLe: string): Promise<{ fichier: string; copie: boolean }> {
  const blob = await enBlob(await dessinerSynthese(c, genereLe))
  const fichier = `Synthèse ${c.Nom.replace(/[\\/:*?"<>|]/g, "-")}.png`
  const url = URL.createObjectURL(blob)
  const a = document.createElement("a")
  a.href = url
  a.download = fichier
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 10_000)
  let copie = false
  try {
    await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })])
    copie = true
  } catch {
    /* presse-papiers refusé : le fichier suffit */
  }
  return { fichier, copie }
}
