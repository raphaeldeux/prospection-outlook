import { useEffect, useState } from "react"
import { InboxIcon, Loader2Icon, RefreshCwIcon, TriangleAlertIcon } from "lucide-react"
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { chargerCampagnesRecues, reprendreCampagne, type CampagneRecue } from "@/lib/api"
import { construireNomCampagne, moisFr } from "@/lib/campagne"
import { pl } from "@/lib/texte"
import { cn } from "@/lib/utils"

const interdits = /[\\/:*?"<>|]/g

const cle = (c: CampagneRecue) => `${c.Expediteur}|${c.Cle}`
const dateFr = (iso: string) => (iso ? iso.split("-").reverse().join("/") : "")

/** « PETTON Nina » → « Nina » (prénom affiché par Outlook après le NOM en majuscules) */
function prenom(nomOutlook: string) {
  const mots = nomOutlook.trim().split(/\s+/)
  const minuscules = mots.filter((m) => m !== m.toUpperCase())
  return minuscules[0] ?? mots[mots.length - 1] ?? ""
}

/** Titre proposé : objet commun + prénom du collègue, sans caractères interdits dans un nom de dossier */
function titrePropose(c: CampagneRecue) {
  const motif = c.Motif.replace(interdits, " ").replace(/\s+/g, " ").trim().slice(0, 60)
  return `${motif} (${prenom(c.NomExpediteur)})`
}

/**
 * Reprise d'une campagne menée par un collègue, dont on était en copie : l'outil repère dans la boîte de réception
 * les vagues de mails du collègue (même objet, un prospect par mail) et crée une campagne avec l'historique de
 * chaque prospect (mails déjà envoyés, réponses), pour continuer la séquence depuis sa propre boîte.
 */
export function ReprendreCampagne(props: { ouvert: boolean; onFermer: () => void; onCreee: (nom: string) => void }) {
  const [liste, setListe] = useState<CampagneRecue[] | null>(null)
  const [erreur, setErreur] = useState("")
  const [choix, setChoix] = useState<CampagneRecue | null>(null)
  const [variantes, setVariantes] = useState<Set<string>>(new Set())
  const [titre, setTitre] = useState("")
  const [mois, setMois] = useState(1)
  const [annee, setAnnee] = useState("")
  const [enCours, setEnCours] = useState(false)
  const [resultat, setResultat] = useState<{ nom: string; journal: string } | null>(null)

  async function charger() {
    setListe(null)
    setErreur("")
    try {
      setListe(await chargerCampagnesRecues())
    } catch (e) {
      setErreur((e as Error).message)
    }
  }

  useEffect(() => {
    if (!props.ouvert) return
    setChoix(null)
    setResultat(null)
    setEnCours(false)
    void charger()
  }, [props.ouvert])

  function choisir(c: CampagneRecue) {
    setChoix(c)
    setVariantes(new Set())
    setTitre(titrePropose(c))
    const [a, m] = c.Premier.split("-").map(Number)
    setAnnee(String(a))
    setMois(m)
    setErreur("")
  }

  function basculer(v: CampagneRecue) {
    setVariantes((s) => {
      const n = new Set(s)
      if (n.has(v.Cle)) n.delete(v.Cle)
      else n.add(v.Cle)
      return n
    })
  }

  const anneeOk = /^\d{4}$/.test(annee)
  const erreurTitre = /[\\/:*?"<>|]/.test(titre) ? 'Caractères interdits : \\ / : * ? " < > |' : ""
  const valide = !!choix && anneeOk && !!titre.trim() && !erreurTitre
  const nbChoisis = choix ? choix.NbContacts + (choix.Variantes ?? []).filter((v) => variantes.has(v.Cle)).reduce((n, v) => n + v.NbContacts, 0) : 0

  async function importer() {
    if (!choix || !valide) return
    setEnCours(true)
    setErreur("")
    try {
      const r = await reprendreCampagne(construireNomCampagne(Number(annee), mois, titre), choix.Expediteur, [choix.Cle, ...variantes])
      setResultat({ nom: r.nom, journal: r.journal })
    } catch (e) {
      setErreur((e as Error).message)
    } finally {
      setEnCours(false)
    }
  }

  return (
    <AlertDialog open={props.ouvert} onOpenChange={(o) => !o && !enCours && props.onFermer()}>
      <AlertDialogContent className="data-[size=default]:max-w-2xl data-[size=default]:sm:max-w-2xl">
        <AlertDialogHeader>
          <AlertDialogTitle>{resultat ? "Campagne reprise" : "Reprendre une campagne reçue en copie"}</AlertDialogTitle>
          <AlertDialogDescription>
            {resultat
              ? "Les mails déjà envoyés par ton collègue sont repris dans le suivi. Rédige l'objet et le texte des étapes suivantes dans l'onglet Textes : tes relances répondront à son dernier mail, avec lui en copie."
              : "Campagnes menées par un collègue dont tu étais en copie (mails de ta boîte de réception, 6 derniers mois). L'historique de chaque prospect est reconstitué à partir des mails cités dans le fil."}
          </AlertDialogDescription>
        </AlertDialogHeader>

        {resultat ? (
          <pre className="max-h-80 overflow-auto rounded-lg bg-muted p-3 font-mono text-xs leading-relaxed whitespace-pre-wrap">
            {resultat.journal}
          </pre>
        ) : liste === null && !erreur ? (
          <p className="flex items-center gap-2 py-6 text-sm text-muted-foreground">
            <Loader2Icon className="size-4 animate-spin" /> Recherche dans ta boîte mail…
          </p>
        ) : (
          <div className="grid max-h-[60vh] gap-3 overflow-auto">
            {liste && liste.length === 0 && (
              <p className="text-sm text-muted-foreground">
                Aucune campagne trouvée : il faut au moins 3 mails d'un même collègue, avec le même objet, envoyés chacun à un prospect et reçus en copie.
              </p>
            )}
            {liste?.map((c) => {
              const actif = choix && cle(choix) === cle(c)
              return (
                <div key={cle(c)} className={cn("rounded-lg border p-3", actif && "border-primary bg-primary/5")}>
                  <label className="flex cursor-pointer items-start gap-3">
                    <input type="radio" name="campagne-recue" className="mt-1" checked={!!actif} onChange={() => choisir(c)} />
                    <span className="grid gap-0.5 text-sm">
                      <span className="font-medium">{c.Motif}</span>
                      <span className="text-muted-foreground">
                        {c.NomExpediteur} · {pl(c.NbContacts, "prospect", "prospects")} ·{" "}
                        {c.Premier === c.Dernier ? `reçus le ${dateFr(c.Premier)}` : `reçus du ${dateFr(c.Premier)} au ${dateFr(c.Dernier)}`}
                      </span>
                    </span>
                  </label>
                  {actif && !!c.Variantes?.length && (
                    <div className="mt-3 grid gap-1.5 border-t pt-3 pl-7 text-sm">
                      <span className="text-muted-foreground">Envoyés les mêmes jours avec un objet proche (version anglaise…) : cocher pour les inclure</span>
                      {c.Variantes.map((v) => (
                        <label key={v.Cle} className="flex cursor-pointer items-start gap-2">
                          <input type="checkbox" className="mt-1" checked={variantes.has(v.Cle)} onChange={() => basculer(v)} />
                          <span>
                            {v.Exemple} <span className="text-muted-foreground">· {pl(v.NbContacts, "prospect", "prospects")}</span>
                          </span>
                        </label>
                      ))}
                    </div>
                  )}
                </div>
              )
            })}

            {choix && (
              <div className="grid gap-3 border-t pt-3">
                <label className="grid gap-1 text-sm">
                  <span className="text-muted-foreground">Titre de la campagne</span>
                  <Input value={titre} onChange={(e) => setTitre(e.target.value)} aria-invalid={!!erreurTitre || undefined} />
                  {erreurTitre && <span className="text-xs text-destructive">{erreurTitre}</span>}
                </label>
                <div className="grid grid-cols-[1fr_7rem] gap-3">
                  <label className="grid gap-1 text-sm">
                    <span className="text-muted-foreground">Mois</span>
                    <select className="h-8 rounded-lg border border-input bg-transparent px-2 text-sm" value={mois} onChange={(e) => setMois(Number(e.target.value))}>
                      {moisFr.map((m, i) => (
                        <option key={m} value={i + 1}>{m[0].toUpperCase() + m.slice(1)}</option>
                      ))}
                    </select>
                  </label>
                  <label className="grid gap-1 text-sm">
                    <span className="text-muted-foreground">Année</span>
                    <Input type="number" min={2000} max={2100} value={annee} onChange={(e) => setAnnee(e.target.value)} aria-invalid={!anneeOk || undefined} />
                  </label>
                </div>
              </div>
            )}
          </div>
        )}

        {erreur && (
          <p className="flex items-start gap-2 text-sm text-destructive">
            <TriangleAlertIcon className="mt-0.5 size-4 shrink-0" /> {erreur}
          </p>
        )}

        <AlertDialogFooter>
          {resultat ? (
            <>
              <AlertDialogCancel>Fermer</AlertDialogCancel>
              <Button onClick={() => props.onCreee(resultat.nom)}>Ouvrir la campagne</Button>
            </>
          ) : (
            <>
              {erreur && liste === null && (
                <Button variant="outline" onClick={() => void charger()}>
                  <RefreshCwIcon /> Réessayer
                </Button>
              )}
              <AlertDialogCancel disabled={enCours}>Annuler</AlertDialogCancel>
              <Button disabled={!valide || enCours} onClick={() => void importer()}>
                {enCours ? <Loader2Icon className="animate-spin" /> : <InboxIcon />}
                {enCours ? "Import en cours…" : choix ? `Reprendre ${pl(nbChoisis, "prospect", "prospects")}` : "Reprendre"}
              </Button>
            </>
          )}
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  )
}
