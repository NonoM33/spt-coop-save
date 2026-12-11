# SPT Coop - sauvegarde partagee

Sauvegarde commune (SPT 4.1.6 + Fika) entre amis. Tout le monde peut heberger,
jouer seul ou rejoindre : la sauvegarde suit toujours.

Raccourci **SPT Coop** sur le Bureau = tableau de bord :

- etat de la sauvegarde (a jour / conflit / hors ligne), qui heberge, niveau des joueurs ;
- `1` jouer en hebergeant (solo ou coop) : sauvegarde envoyee toutes les 3 min et a la fin ;
- `2` rejoindre l'hote ;
- `3` synchroniser / regler un conflit ;
- `4` mods : marche sp-mod.com (recherche, installation en un clic avec dependances),
  activer / desactiver / supprimer / mettre a jour, pour tout le groupe ;
- `5` reglages de partie (partages, via SVM) : XP, competences, niveau du marche, planque
  (temps de construction, de fabrication, coffre scav, carburant) ; `A` avance = n'importe quelle
  valeur SVM ; `G` ouvre Greed (l'appli SVM) sur le preset du groupe ; langue (par joueur) ;
- `6` historique : revenir a une ancienne sauvegarde.

Fonctionnement :

- `save/` : profils et reglages des mods. Synchro "a 3 versions" par fichier (ce PC, GitHub,
  derniere version synchronisee) : un seul cote change -> applique automatiquement ;
  les deux -> on choisit (niveau, XP et date affiches). Backups locaux dans `<SPT>\_coop-local\backups`.
- Reglages SVM : un seul preset partage (`save/mods/[SVM] Server Value Modifier`), qu'on le
  change dans SPT Coop, dans Greed ou a la main. Fusion champ par champ : deux joueurs qui
  changent des valeurs differentes en meme temps gardent les deux changements ; seule la MEME
  valeur changee des deux cotes demande un choix (l'hote fait foi pendant sa session).
  Chaque changement est decrit dans l'historique ("[Charles] reglages : construction x1 -> x0.1")
  et affiche sur le tableau de bord. Modifiable meme pendant qu'on heberge (touche `R`) :
  actif au prochain demarrage du serveur, redemarrage propose.
- Reglages du serveur SPT (`SPT_Data/configs`) : la page web `http://127.0.0.1:6969/configs` ne sait
  pas les enregistrer ("Appliquer" = en memoire, perdu au redemarrage). Dans SPT Coop > Reglages :
  `C` edite les fichiers directement ; `I` importe un preset de la page (icone marque-page), en
  montrant fichier par fichier ce qui change (un preset contient aussi ce que les mods changent
  au demarrage). Les fichiers modifies sont partages (`save/spt-configs`, fusion champ par champ,
  `http.json` jamais) et remis apres une mise a jour de SPT. Actif au prochain demarrage du serveur.
- `host.lock` : qui heberge, avec un signe de vie toutes les 3 min (repris apres 15 min de silence).
- `coop.json` : version de SPT et liste des mods du groupe (id, version, lien, dependances).
  Chaque PC installe / met a jour / retire tout seul pour coller a cette liste.
  Une dependance (`auto`) part toute seule quand plus aucun mod n'en a besoin.
- `hosts.json` : adresses Tailscale (reseau prive) de chaque hote.
- `scripts/` : `Coop.ps1` + `lib/` (affichage, mods, SVM).
- Mises a jour automatiques : les scripts sont dans ce depot. A chaque synchro, si `scripts/`
  a change, la fenetre SPT Coop se relance toute seule sur la nouvelle version (un hebergement
  en cours est repris, le serveur continue de tourner). Rien a reinstaller.

Ne jamais mettre de mot de passe, cle ou jeton dans ce depot : il est public.
