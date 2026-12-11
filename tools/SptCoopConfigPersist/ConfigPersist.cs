// SPT Coop - Config Persist
// La page /configs de SPT (SIC) n'enregistre les configs de SPT qu'en mémoire ("Appliquer") :
// tout revient à zéro au redémarrage du serveur. Ce mod écrit en plus sur le disque
// (SPT_Data/configs) EXACTEMENT les valeurs que la personne a changées dans la page,
// et rien d'autre : on compare à ce qui tournait juste avant, donc ce que les autres
// mods (SVM, SAIN, Questing Bots...) changent eux-mêmes au démarrage n'est jamais figé.
// SPT Coop partage ensuite ces fichiers avec le groupe.
using System.Reflection;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using HarmonyLib;
using SPTarkov.DI.Annotations;
using SPTarkov.Server.Core.DI;
using SPTarkov.Server.Core.Models.Spt.Mod;
using SPTarkov.Common.Models.Logging;
using SPTarkov.Server.Web.Services;

namespace SptCoop.ConfigPersist;

public record ModMetadata : IModMetadata
{
    public string ModGuid { get; init; } = "com.nonom33.sptcoop.configpersist";
    public string Name { get; init; } = "SPT Coop - Config Persist";
    public string Author { get; init; } = "NonoM33";
    public List<string>? Contributors { get; init; } = [];
    public SemanticVersioning.Version Version { get; init; } = new("1.0.0");
    public SemanticVersioning.Range SptVersion { get; init; } = new("~4.1.0");
    public List<string>? Incompatibilities { get; init; } = [];
    public Dictionary<string, SemanticVersioning.Range>? ModDependencies { get; init; } = [];
    public string? Url { get; init; } = "https://github.com/NonoM33/spt-coop-save";
    public string License { get; init; } = "MIT";
    public bool HasPrepatcher { get; init; } = false;
}

[Injectable(TypePriority = OnLoadOrder.PostLoad + 1)]
public class ConfigPersist(ISptLogger<ConfigPersist> logger) : IOnLoad
{
    private static ISptLogger<ConfigPersist>? _log;
    private static readonly JsonSerializerOptions _write = new() { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public Task OnLoadAsync(CancellationToken cancellationToken)
    {
        _log = logger;
        try
        {
            var target = AccessTools.Method(typeof(ConfigEditorService), nameof(ConfigEditorService.ApplyToRuntimeAsync), [typeof(string), typeof(string)]);
            var prefix = typeof(ConfigPersist).GetMethod(nameof(Prefix), BindingFlags.Static | BindingFlags.NonPublic)!;
            new Harmony("com.nonom33.sptcoop.configpersist").Patch(target, prefix: new HarmonyMethod(prefix));
            logger.Info("[SPT Coop] Page /configs : 'Appliquer' est aussi enregistre sur le disque (partage avec le groupe).");
        }
        catch (Exception e)
        {
            logger.Error($"[SPT Coop] Config Persist inactif : {e.Message}");
        }
        return Task.CompletedTask;
    }

    private static void Prefix(ConfigEditorService __instance, string configId, string json)
    {
        try { Persist(__instance, configId, json); }
        catch (Exception e) { _log?.Error($"[SPT Coop] enregistrement sur le disque impossible ({configId}) : {e.Message}"); }
    }

    private static void Persist(ConfigEditorService svc, string configId, string json)
    {
        // Task.Run : pas de blocage du contexte Blazor pendant qu'on lit l'état actuel
        var snap = Task.Run(() => svc.GetSnapshotAsync(configId)).GetAwaiter().GetResult();
        if (snap.Summary.IsRegisteredConfig) return;                 // configs de mods : la page a déjà "Enregistrer"
        var fileName = snap.Summary.FileName;
        if (string.IsNullOrEmpty(fileName) || fileName.Equals("http.json", StringComparison.OrdinalIgnoreCase)) return;
        var path = Path.Combine("SPT_Data", "configs", fileName);
        if (!File.Exists(path)) return;

        var before = JsonNode.Parse(snap.RuntimeJson);
        var edited = JsonNode.Parse(svc.FormatJson(configId, json));
        var changes = new List<(List<string> Path, JsonNode? Value)>();
        Diff(before, edited, [], changes);
        if (changes.Count == 0) return;

        var disk = JsonNode.Parse(File.ReadAllText(path)) as JsonObject ?? throw new InvalidDataException("fichier illisible");
        foreach (var (p, v) in changes) Set(disk, p, v?.DeepClone());
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, disk.ToJsonString(_write));
        File.Move(tmp, path, true);
        _log?.Info($"[SPT Coop] {fileName} : {changes.Count} valeur(s) gardee(s) sur le disque ({string.Join(", ", changes.Take(4).Select(c => string.Join('.', c.Path)))}{(changes.Count > 4 ? ", ..." : "")})");
    }

    // valeurs changées entre avant et après (objets parcourus, valeurs et listes comparées en bloc)
    private static void Diff(JsonNode? a, JsonNode? b, List<string> path, List<(List<string>, JsonNode?)> outList)
    {
        if (a is JsonObject oa && b is JsonObject ob)
        {
            foreach (var (k, vb) in ob)
            {
                var p = new List<string>(path) { k };
                if (oa.TryGetPropertyValue(k, out var va)) Diff(va, vb, p, outList);
                else outList.Add((p, vb));
            }
            return;
        }
        if (!JsonNode.DeepEquals(a, b)) outList.Add((path, b));
    }

    private static void Set(JsonObject root, List<string> path, JsonNode? value)
    {
        if (path.Count == 0) return;
        JsonObject cur = root;
        for (var i = 0; i < path.Count - 1; i++)
        {
            if (cur[path[i]] is not JsonObject next) { next = new JsonObject(); cur[path[i]] = next; }
            cur = next;
        }
        cur[path[^1]] = value;
    }
}
