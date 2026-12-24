using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Agent;
using Negaflow.Shell.Agent.Tools;
using Negaflow.Shell.Print;
using static Negaflow.Shell.UnitTests.TestAssert;

namespace Negaflow.Shell.UnitTests.Agent;

/// <summary>에이전트 제어 통로와 도구. macOS <c>AgentControlTests</c> 와 같은 약속을 확인합니다.</summary>
internal static class AgentControlTests
{
    public static void Run()
    {
        VerifySettingsAndRevert();
        VerifyRefusals();
        VerifyScreenRules();
        VerifyLibraryTools();
        VerifyPermissions();
        VerifyExportAndPrint();
        VerifyPrintMerge();
    }

    private static string One(int index) => $"\"{AgentTestApp.Reference(index)}\"";

    private static bool Ok(JsonObject reply) => reply["ok"]!.GetValue<bool>();

    private static void Refused(JsonObject reply, string message) => Check(
        !Ok(reply) && reply["error"]!.GetValue<string>().Contains(message, StringComparison.Ordinal),
        $"agent refusal '{message}': {reply.ToJsonString()}");

    private static void Accepted(JsonObject reply, string name) => Check(Ok(reply), $"{name}: {reply.ToJsonString()}");

    private static void Begin(AgentTestClient client, string conversation, string turn, string permission) => Accepted(
        client.Ask("turn.begin", new JsonObject { ["turn"] = turn, ["permission"] = permission }, conversation),
        "agent_turn_begins");

    private static void VerifySettingsAndRevert()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        JsonObject hello = client.Ask("hello");
        Check(hello["body"]?["protocol"]?.GetValue<int>() == 1, $"agent_hello: {hello.ToJsonString()}");

        Begin(client, "c1", "t1", "auto");
        Accepted(client.Tool("develop_set",
            $$$"""{"photos":[{{{One(1)}}},{{{One(2)}}}],"set":{"exposure":0.25,"contrast":0.2}}""", "c1"), "agent_sets_two");
        Accepted(client.Tool("develop_set",
            $$$"""{"photos":[{{{One(2)}}}],"adjust":{"exposure":0.5}}""", "c1"), "agent_adjusts_one");
        Check(app.Frame(1).Tone.Exposure == 0.25 && app.Frame(2).Tone.Exposure == 0.75 &&
              app.Frame(3).Tone.Exposure == 0, "agent_changes_only_named_photos");
        _ = client.Ask("turn.end", conversation: "c1");

        JsonObject turns = client.Ask("turn.revertible", conversation: "c1");
        Check(turns["body"]?["turns"]?.ToJsonString() == "[\"t1\"]", $"agent_turn_is_revertible: {turns.ToJsonString()}");
        JsonObject reverted = client.Ask("turn.revert", new JsonObject { ["turn"] = "t1" }, "c1");
        Check(reverted["body"]?["photos"]?.GetValue<int>() == 2 && app.Frame(1).Tone.Exposure == 0 &&
              app.Frame(2).Tone.Exposure == 0 && app.Frame(2).Tone.Contrast == 0,
              $"agent_revert_restores: {reverted.ToJsonString()}");
    }

    private static void VerifyRefusals()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        Refused(client.Tool("develop_set", $$$"""{"photos":[{{{One(1)}}},{{{One(2)}}}],"set":{"exposure":9,"contrast":0.3}}"""), "exposure");
        Refused(client.Tool("develop_set", $$$"""{"photos":[{{{One(1)}}}],"set":{"nope":1}}"""), "nope");
        Refused(client.Tool("develop_set", """{"photos":["zzzz9999"],"set":{"exposure":1}}"""), "zzzz9999");
        Check(app.Frame(1).Tone.Contrast == 0 && app.Frame(2).Tone.Contrast == 0, "agent_bad_value_changes_nothing");
        Refused(client.Ask("nope"), "unknown op");
        Refused(client.Tool("nope", "{}"), "nope");
        client.Send("not json");
        Refused(client.Receive(), "invalid JSON");
        Refused(client.Tool("scan", """{"action":"status"}"""), "scanner is not ready");
    }

    private static void VerifyScreenRules()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        Accepted(client.Tool("develop_set", $$$"""{"photos":[{{{One(1)}}}],"process":"bw_negative","target":"print"}"""), "agent_process");
        Check(app.Frame(1).Route.FilmType == FilmType.BlackAndWhiteNegative && app.Frame(1).DevelopTarget == DevelopTarget.Print,
            "agent_process_changes_film_and_target");

        foreach ((string mode, double shadow) in new[] { ("selenium", 285.0), ("sepia", 32.0) })
        {
            Accepted(client.Tool("develop_set",
                $$$$"""{"photos":[{{{{One(1)}}}}],"set":{"bwToning":{"mode":"{{{{mode}}}}"}}}"""), "agent_tone_mode");
            Check(app.Frame(1).BwToning is { Strength: 0.45 } tone && tone.ShadowHue == shadow,
                "agent_tone_mode_starts_from_its_own_hues");
        }

        JsonObject cropped = client.Tool("transform", $$$"""{"photos":[{{{One(1)}}}],"crop":[0.1,0.2,0.5,0.4]}""");
        Accepted(cropped, "agent_crop");
        JsonObject read = client.Tool("develop_get", $$$"""{"photos":[{{{One(1)}}}]}""");
        Check(read.ToJsonString().Contains("[0.1,0.2,0.5,0.4]", StringComparison.Ordinal),
            $"agent_crop_reads_back_top_left: {read.ToJsonString()}");

        JsonObject large = client.Tool("photo_view", $$$"""{"photos":[{{{One(1)}}}],"mode":"look","size":"large"}""");
        Check(Ok(large) && large["images"]!.AsArray().Count == 1, $"agent_large_view_has_an_image: {large.ToJsonString()}");
        Accepted(client.Tool("develop_options", """{"topics":["targets","looks","film_looks","settings"]}"""), "agent_options");
        JsonObject state = client.Tool("app", """{"action":"state"}""");
        Check(Ok(state) && state["body"]?["tab"]?.GetValue<string>() == "library", $"agent_state: {state.ToJsonString()}");
        Accepted(client.Tool("app", """{"action":"show","tab":"develop"}"""), "agent_show");
        Check(app.Tab == WorkspaceModule.Develop, "agent_show_changes_the_tab");
        Accepted(client.Tool("app", """{"action":"undo"}"""), "agent_undo");
    }

    private static void VerifyLibraryTools()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        Accepted(client.Tool("library_edit",
            $$$"""{"action":"create_collection","name":"Trip","photos":[{{{One(1)}}},{{{One(3)}}}]}"""), "agent_collection");
        Accepted(client.Tool("develop_set", """{"photos":["collection:Trip"],"set":{"shadow":0.1}}"""), "agent_collection_target");
        Check(app.Frame(1).Tone.Shadow == 0.1 && app.Frame(2).Tone.Shadow == 0 && app.Frame(3).Tone.Shadow == 0.1,
            "agent_collection_limits_the_edit");
        JsonObject list = client.Tool("library_browse", """{"list":"photos","in":["collection:Trip"]}""");
        Check(list["body"]?["photos"]?.AsArray().Count == 2, $"agent_collection_lists: {list.ToJsonString()}");
        Accepted(client.Tool("library_edit", $$$"""{"action":"rate","photos":[{{{One(2)}}}],"rating":4}"""), "agent_rate");
        Accepted(client.Tool("library_edit", """{"action":"create_collection","name":"Best","filter":{"rating_min":4}}"""),
            "agent_smart_collection");
        JsonObject best = client.Tool("library_browse", """{"list":"photos","in":["collection:Best"]}""");
        Check(best["body"]?["photos"]?.AsArray().Count == 1, $"agent_smart_collection_is_a_target: {best.ToJsonString()}");
        JsonObject rated = client.Tool("library_browse", """{"list":"photos","filter":{"rating_min":3}}""");
        Check(rated["body"]?["photos"]?.AsArray().Count == 1, $"agent_filter: {rated.ToJsonString()}");
        Refused(client.Tool("library_browse", """{"list":"photos","filter":{"nope":1}}"""), "nope");
        foreach ((string filter, int expected) in new[]
        {
            ("""{"fileName":["*source-1*"]}""", 1),
            ("""{"fileName":["source-1","rce-2.tif"]}""", 2),
            ("""{"fileName":["*"],"text":"*source*"}""", 3),
        })
        {
            JsonObject found = client.Tool("library_browse", $$"""{"list":"photos","filter":{{filter}}}""");
            Check(found["body"]?["photos"]?.AsArray().Count == expected, $"agent_name_filter {filter}: {found.ToJsonString()}");
        }
    }

    private static void VerifyPermissions()
    {
        using AgentTestApp app = new();
        using AgentTestClient window = app.Connect();
        Accepted(window.HelloAsWindow(), "agent_window_registers");
        Begin(window, "read", "t", "read");
        Refused(window.Tool("develop_set", $$$"""{"photos":[{{{One(1)}}}],"set":{"contrast":0.2}}""", "read"), "read");
        Check(app.Frame(1).Tone.Contrast == 0, "agent_read_only_changes_nothing");

        Begin(window, "risky", "t", "risky");
        window.SendTool("library_edit", $$$"""{"action":"remove_from_library","photos":[{{{One(3)}}}]}""", "risky");
        JsonObject question = window.Receive();
        Check(question["event"]?.GetValue<string>() == "approval" && app.FrameCount == 3,
            $"agent_asks_first: {question.ToJsonString()}");
        AnswerApproval(window, question, allow: false, expectOk: false);
        Check(app.FrameCount == 3, "agent_declined_removes_nothing");

        window.SendTool("library_edit", $$$"""{"action":"remove_from_library","photos":[{{{One(3)}}}]}""", "risky");
        AnswerApproval(window, window.Receive(), allow: true, expectOk: true);
        Check(app.FrameCount == 2, "agent_allowed_removes_one");

        Begin(window, "auto", "t", "auto");
        Accepted(window.Tool("library_edit", """{"action":"create_collection","name":"Temporary"}""", "auto"), "agent_collection");
        Accepted(window.Tool("library_edit", """{"action":"delete_collection","collection":"Temporary"}""", "auto"),
            "agent_automatic_does_not_ask_for_a_collection");
        Accepted(window.Tool("library_edit", $$$"""{"action":"virtual_copy","photos":[{{{One(1)}}}]}""", "auto"), "agent_copy");
        JsonObject copied = window.Ask("turn.revertible", conversation: "auto");
        Check(copied["body"]?["turns"]?.AsArray().Count == 0, $"agent_organising_is_not_revertible: {copied.ToJsonString()}");
        window.SendTool("library_edit", $$$"""{"action":"remove_from_library","photos":[{{{One(2)}}}]}""", "auto");
        AnswerApproval(window, window.Receive(), allow: false, expectOk: false);
        Check(app.FrameCount == 3, "agent_automatic_still_asks_before_losing_a_photo");
    }

    /// <summary>허락 요청에 답합니다. 답의 확인과 도구의 결과는 어느 쪽이 먼저 올지 정해져 있지 않습니다.</summary>
    private static void AnswerApproval(AgentTestClient window, JsonObject question, bool allow, bool expectOk)
    {
        window.SendRequest("approval.answer", new JsonObject
        {
            ["approval"] = question["approval"]!.DeepClone(), ["allow"] = allow,
        });
        JsonObject[] replies = [window.Receive(), window.Receive()];
        int waiting = replies.Min(reply => reply["id"]!.GetValue<int>());
        JsonObject tool = replies.Single(reply => reply["id"]!.GetValue<int>() == waiting);
        Check(Ok(tool) == expectOk, $"agent_approval_{allow}: {tool.ToJsonString()}");
    }

    private static void VerifyExportAndPrint()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        string folder = Path.GetTempPath().Replace("\\", "/", StringComparison.Ordinal);
        JsonObject settings = client.Tool("export",
            $$$"""{"action":"settings","settings":{"format":"png","png_bits":8,"dpi":150,"folder":"{{{folder}}}","metadata":"removeLocation"}}""");
        Check(settings["body"]?["settings"]?["png_bits"]?.GetValue<int>() == 8 &&
              app.Current.Export.MetadataPolicy == Negaflow.Interop.ExportMetadataPolicy.RemoveLocation,
              $"agent_export_settings: {settings.ToJsonString()}");
        Refused(client.Tool("export", """{"action":"settings","settings":{"png_bits":12}}"""), "png_bits must be 8 or 16");
        Refused(client.Tool("export", """{"action":"settings","settings":{"name_pattern":"{nope}"}}"""), "name_pattern can use");
        Refused(client.Tool("export", """{"action":"settings","settings":{"folder":"Z:/missing/folder"}}"""), "not an existing folder");
        Refused(client.Tool("export", """{"action":"pause"}"""), "cannot pause");

        Accepted(client.Tool("export", """{"action":"save_recipe","recipe":"Web"}"""), "agent_recipe_saved");
        Refused(client.Tool("export", """{"action":"save_recipe","recipe":"Web"}"""), "name may already be used");
        _ = client.Tool("export", """{"action":"settings","settings":{"dpi":300}}""");
        Accepted(client.Tool("export", """{"action":"apply_recipe","recipe":"Web"}"""), "agent_recipe_applied");
        Check(app.Current.Export.Dpi == 150, "agent_recipe_restores_dpi");

        Accepted(client.Tool("export", $$$"""{"action":"export","photos":[{{{One(2)}}},{{{One(3)}}}]}"""), "agent_export");
        Accepted(client.Tool("print", $$$"""{"action":"quick_export","photos":[{{{One(1)}}}]}"""), "agent_print_export");
        Check(app.Exports.Count == 2 && app.Exports[0] is { Print: false, Quick: false, Photos.Length: 2 } &&
              app.Exports[1] is { Print: true, Quick: true, Photos.Length: 1 }, "agent_export_uses_the_selection");
    }

    private static void VerifyPrintMerge()
    {
        PrintPreferences before = new();
        JsonObject read = AgentPrintTool.Describe(before);
        Check(PrintPreferencesEqual(AgentPrintTool.Merge(before, read), before.Normalize()),
            "agent_print_settings_round_trip");
        PrintPreferences changed = AgentPrintTool.Merge(before, JsonNode.Parse(
            """{"margin_mm":12,"layout":"contactSheet","package":{"contactRows":4,"horizontalSpacingMM":3}}""")!);
        Check(changed is { MarginMm: 12, LayoutMode: PrintLayoutMode.ContactSheet, ContactRows: 4, HorizontalSpacingMm: 3 },
            "agent_print_changes_named_settings");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"nope":1}""")!), "unknown print setting nope");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"package":{"contactRows":9999}}""")!), "package.contactRows");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"layout":"nope"}""")!), "wrong value");
    }

    private static bool PrintPreferencesEqual(PrintPreferences one, PrintPreferences other) =>
        JsonNode.DeepEquals(AgentPrintTool.Describe(one), AgentPrintTool.Describe(other));

    private static void ThrowsAgent(Action action, string message)
    {
        try
        {
            action();
            Check(false, $"agent expected '{message}'");
        }
        catch (AgentToolException error)
        {
            Check(error.Message.Contains(message, StringComparison.Ordinal), $"agent expected '{message}': {error.Message}");
        }
    }
}
