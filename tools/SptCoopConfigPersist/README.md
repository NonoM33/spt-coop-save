# SptCoopConfigPersist (mod serveur SPT 4.1)

La page `/configs` de SPT n'enregistre les configs de SPT qu'en memoire ("Appliquer") :
tout revient a zero au redemarrage. Ce mod ecrit en plus dans `SPT_Data/configs` les
valeurs que la personne a changees dans la page (comparees a ce qui tournait juste avant :
ce que les autres mods changent au demarrage n'est jamais fige). SPT Coop partage ensuite
ces fichiers avec le groupe.

SPT Coop l'installe tout seul (`scripts/server-mod` -> `user/mods`).

Compiler (references = DLL de SPT_Runtime) :

    dotnet build -c Release -p:SptRefs=E:/Games/SPT/SPT_Runtime
