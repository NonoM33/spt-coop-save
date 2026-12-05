# SPT Coop - sauvegarde partagee

Sauvegarde commune (SPT 4.1.6 + Fika) entre amis. Tout le monde peut heberger,
jouer seul ou rejoindre : la sauvegarde suit toujours.

Raccourci **SPT Coop** sur le Bureau = tableau de bord :

- etat de la sauvegarde (a jour / conflit / hors ligne), qui heberge, niveau des joueurs ;
- `1` jouer en hebergeant (solo ou coop) : sauvegarde envoyee toutes les 3 min et a la fin ;
- `2` rejoindre l'hote ;
- `3` synchroniser / regler un conflit ;
- `4` historique : revenir a une ancienne sauvegarde.

Fonctionnement :

- `save/` : profils et reglages des mods. Synchro "a 3 versions" par fichier (ce PC, GitHub,
  derniere version synchronisee) : un seul cote change -> applique automatiquement ;
  les deux -> on choisit (niveau, XP et date affiches). Backups locaux dans `<SPT>\_coop-local\backups`.
- `host.lock` : qui heberge, avec un signe de vie toutes les 3 min (repris apres 15 min de silence).
- `coop.json` : version de SPT et liste des mods (telecharges depuis leurs pages officielles).
- `hosts.json` : adresses Tailscale (reseau prive) de chaque hote.

Ne jamais mettre de mot de passe, cle ou jeton dans ce depot : il est public.
