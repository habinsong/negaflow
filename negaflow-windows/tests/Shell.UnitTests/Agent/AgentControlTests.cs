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
        VerifyEachPhoto();
        VerifyAskingTheModel();
        VerifyRefusals();
        VerifyPlaces();
        VerifyScreenRules();
        VerifyLibraryTools();
        VerifyPermissions();
        VerifyExportAndPrint();
        VerifyPrintMerge();
        VerifyViewWaitsForRendering();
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
            $$$$"""{"photos":[{{{{One(1)}}}},{{{{One(2)}}}}],"same":{"set":{"exposure":0.25,"contrast":0.2}}}""", "c1"), "agent_sets_two");
        Accepted(client.Tool("develop_set",
            $$$$"""{"photos":[{{{{One(2)}}}}],"same":{"adjust":{"exposure":0.5}}}""", "c1"), "agent_adjusts_one");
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

    private static void VerifyEachPhoto()
    {
        System.Collections.Concurrent.ConcurrentBag<double> drawn = [];
        using AgentTestApp app = new(new ThumbnailLifecycleTests.PixelExporter((request, _) => drawn.Add(request.ExposureStops)));
        using AgentTestClient client = app.Connect();
        Accepted(client.Tool("photo_view", """{"photos":["all"]}"""), "agent_look_before");
        drawn.Clear();
        JsonObject reply = client.Tool("develop_set",
            $$$"""{"photos":[{{{One(1)}}}],"same":{"set":{"contrast":0.2,"exposure":0.5}},"each":[{"photo":{{{One(2)}}},"seen":"dark","set":{"exposure":0.75}},{"photo":{{{One(3)}}},"seen":"bright","set":{"exposure":-1,"contrast":0}}]}""");
        Accepted(reply, "agent_each");
        Check(app.Frame(1).Tone is { Exposure: 0.5, Contrast: 0.2 } && app.Frame(2).Tone is { Exposure: 0.75, Contrast: 0.2 } &&
              app.Frame(3).Tone is { Exposure: -1, Contrast: 0 }, "agent_each_photo_gets_its_own_values");
        JsonNode?[] listed = [.. reply["body"]!["photos"]!.AsArray()];
        Check(reply["images"]?.AsArray().Count == 1 && listed.Length == 3 && listed.Select((photo, index) =>
                photo!["id"]!.GetValue<string>() == AgentTestApp.Reference(index + 1) && photo["n"]!.GetValue<int>() == index + 1 &&
                photo["luma_5_50_95"]!.AsArray().Count == 3 && photo["rendering"] is null).All(same => same) &&
              listed[2]!["settings"]!["exposure"]!.GetValue<double>() == -1, $"agent_each_answers_with_the_result: {reply.ToJsonString()}");
        Check(drawn.Order().SequenceEqual([-1.0, 0.5, 0.75]), $"agent_each_draws_only_the_new_values: {string.Join(' ', drawn)}");
        Accepted(client.Tool("app", """{"action":"undo"}"""), "agent_each_undo");
        Check(Enumerable.Range(1, 3).All(index => app.Frame(index).Tone is { Exposure: 0, Contrast: 0 }),
            "agent_each_is_one_undo_step");
    }

    private static void VerifyAskingTheModel()
    {
        string request = $$$"""{"asks":[{"photos":[{{{One(1)}}},{{{One(2)}}}],"ask":"조금 밝게"},{"photos":[{{{One(3)}}}],"ask":"어둡게"},{"photos":[{{{One(2)}}}],"ask":"차갑게"}]}""";
        string[] words = ["조금 밝게", "차갑게", "어둡게"];
        using AgentTestApp app = new(new ThumbnailLifecycleTests.PixelExporter((_, _) => { }));
        using AgentTestClient client = app.Connect();
        Refused(client.Tool("develop_set", request), "asks works only in the negaflow window");
        Accepted(client.HelloAsWindow(), "agent_window");

        JsonObject[] Questions()
        {
            client.SendTool("develop_set", request, "c");
            List<JsonObject> asked = [];
            while (asked.Count < 3)
            {
                JsonObject message = client.Receive();
                if (message["event"]?.GetValue<string>() == "decide")
                {
                    asked.Add(message);
                }
            }
            return [.. asked];
        }
        JsonObject Result(params (JsonObject Question, string Answer)[] answers)
        {
            foreach ((JsonObject question, string answer) in answers)
            {
                JsonObject value = (JsonObject)JsonNode.Parse(answer)!;
                value["decision"] = question["decision"]!.DeepClone();
                client.SendRequest("decide.answer", value);
            }
            // 답을 받았다는 응답 셋과 도구의 결과가 섞여 온다. 결과의 번호가 가장 앞선다.
            List<JsonObject> replies = [];
            while (replies.Count < answers.Length + 1)
            {
                JsonObject message = client.Receive();
                if (message["event"] is null)
                {
                    replies.Add(message);
                }
            }
            return replies.MinBy(message => message["id"]!.GetValue<int>())!;
        }

        JsonObject[] asked = Questions();
        Check(asked.Select((question, index) => question["ask"]!.GetValue<string>() == words[index] &&
                question["images"]!.AsArray().Count == 1 && question["body"]!["sliders"] is not null &&
                question["body"]!["photos"]!.AsArray().Single()!["id"]!.GetValue<string>() == AgentTestApp.Reference(index + 1)).All(same => same),
            $"agent_asks_with_the_words_and_the_photos: {string.Join(' ', asked.Select(question =>
                $"{question["ask"]} {question["images"]!.AsArray().Count} {question["body"]!["photos"]!.ToJsonString()}"))}");
        JsonObject result = Result(
            (asked[2], """{"error":"no answer"}"""),
            (asked[0], $$$"""{"each":[{"photo":{{{One(1)}}},"set":{"exposure":0.4}}]}"""),
            (asked[1], $$$"""{"each":[{"photo":{{{One(2)}}},"set":{"exposure":9}}]}"""));
        Check(app.Frame(1).Tone.Exposure == 0.4 && app.Frame(2).Tone.Exposure == 0 && app.Frame(3).Tone.Exposure == 0 &&
              result["body"]!["missed"]!.AsArray().Select(miss => miss!["photo"]!.GetValue<string>())
                  .SequenceEqual([AgentTestApp.Reference(2), AgentTestApp.Reference(3)]),
            $"agent_ask_applies_what_it_got: {result.ToJsonString()}");
        Accepted(client.Tool("app", """{"action":"undo"}"""), "agent_ask_undo");
        Check(app.Frame(1).Tone.Exposure == 0, "agent_ask_is_one_undo_step");

        asked = Questions();
        Refused(Result(
            (asked[0], $$$"""{"each":[{"photo":{{{One(1)}}},"set":{"exposure":0.4}}]}"""),
            (asked[1], """{"stopped":true}"""),
            (asked[2], """{"stopped":true}""")), "nothing was changed");
        Check(app.Frame(1).Tone.Exposure == 0, "agent_stopped_ask_changes_nothing");
    }

    private static void VerifyPlaces()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        double[] Exposures() => [.. Enumerable.Range(1, 3).Select(index => app.Frame(index).Tone.Exposure)];
        app.Shown = [AgentTestApp.Id(3), AgentTestApp.Id(1), AgentTestApp.Id(2)];
        Accepted(client.Tool("develop_set", """{"photos":["shown:1..2"],"same":{"set":{"exposure":0.3}}}"""), "agent_places");
        Check(Exposures().SequenceEqual([0.3, 0, 0.3]), $"agent_places_follow_the_screen: {string.Join(' ', Exposures())}");
        Accepted(client.Tool("develop_set", """{"each":[{"photo":"shown:-1","seen":"dark","set":{"exposure":1}}]}"""), "agent_last_place");
        Check(Exposures().SequenceEqual([0.3, 1, 0.3]), $"agent_last_place_is_counted_from_the_end: {string.Join(' ', Exposures())}");
        Refused(client.Tool("develop_set", """{"photos":["shown:4"],"same":{"set":{"exposure":0}}}"""), "no photo at place 4; 3 are shown");
        Refused(client.Tool("develop_set", """{"photos":["shown:0"],"same":{"set":{"exposure":0}}}"""), "unknown place 0");
        app.Shown = [AgentTestApp.Id(2)];
        JsonObject state = client.Tool("app", "{}");
        Check(state["body"]?["shown_count"]?.GetValue<int>() == 1, $"agent_state_counts_what_is_shown: {state.ToJsonString()}");
    }

    private static void VerifyRefusals()
    {
        using AgentTestApp app = new();
        using AgentTestClient client = app.Connect();
        Refused(client.Tool("develop_set", $$$$"""{"photos":[{{{{One(1)}}}},{{{{One(2)}}}}],"same":{"set":{"exposure":9,"contrast":0.3}}}"""), "exposure");
        Refused(client.Tool("develop_set", $$$$"""{"photos":[{{{{One(1)}}}}],"same":{"set":{"nope":1}}}"""), "nope");
        Refused(client.Tool("develop_set", """{"photos":["zzzz9999"],"same":{"set":{"exposure":1}}}"""), "zzzz9999");
        Refused(client.Tool("develop_set", $$$$"""{"photos":[{{{{One(1)}}}}],"same":{"adjust":{"contrast":0.1,"shadow":18}}}"""), "shadow goes from -1");
        Refused(client.Tool("develop_set", """{"same":{"set":{"exposure":1}}}"""), "photos, asks or each");
        Refused(client.Tool("develop_set",
            $$$"""{"each":[{"photo":{{{One(1)}}},"set":{"contrast":0.3}},{"photo":{{{One(1)}}},"set":{"contrast":0.1}}]}"""), "in each twice");
        Refused(client.Tool("develop_set", """{"each":[{"photo":"all","set":{"contrast":0.3}}]}"""), "exactly one photo");
        Refused(client.Tool("local_adjust",
            $$$"""{"photo":{{{One(1)}}},"mode":"dodge","mask":{"kind":"radial","center":[0.5,0.5],"radius":0.2,"feather":0.1}}"""), "amount is required");
        Refused(client.Tool("local_adjust",
            $$$"""{"photo":{{{One(1)}}},"mode":"dodge","amount":0.2,"mask":{"kind":"radial","center":[0.5,0.5],"radius":0.2}}"""), "mask.feather is required");
        Refused(client.Tool("develop_set",
            $$$"""{"each":[{"photo":{{{One(1)}}},"set":{"contrast":0.3}},{"photo":{{{One(2)}}},"set":{"contrast":4}}]}"""), "contrast");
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
                $$$$$"""{"photos":[{{{{{One(1)}}}}}],"same":{"set":{"bwToning":{"mode":"{{{{{mode}}}}}"}}}}"""), "agent_tone_mode");
            Check(app.Frame(1).BwToning is { Strength: 0.45 } tone && tone.ShadowHue == shadow,
                "agent_tone_mode_starts_from_its_own_hues");
        }

        JsonObject cropped = client.Tool("transform", $$$"""{"photos":[{{{One(1)}}}],"crop":[0.1,0.2,0.5,0.4]}""");
        Accepted(cropped, "agent_crop");
        JsonObject read = client.Tool("develop_get", $$$"""{"photos":[{{{One(1)}}}]}""");
        Check(read.ToJsonString().Contains("[0.1,0.2,0.5,0.4]", StringComparison.Ordinal),
            $"agent_crop_reads_back_top_left: {read.ToJsonString()}");

        JsonObject large = client.Tool("photo_view", $$$"""{"photos":[{{{One(1)}}}],"size":"large"}""");
        Check(Ok(large) && large["images"]!.AsArray().Count == 1 && large["body"]!["sliders"]!.AsObject().Sum(
            range => range.Value!.AsArray().Count) == AgentDevelopFields.Numbers.Count, $"agent_large_view_has_an_image: {large.ToJsonString()}");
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
        Accepted(client.Tool("develop_set", """{"photos":["collection:Trip"],"same":{"set":{"shadow":0.1}}}"""), "agent_collection_target");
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
        app.AnnounceApplication();
        Check(window.Receive()["event"]?.GetValue<string>() == "application", "agent_window_hears_presentation_changes");
        app.Work = new JsonObject { ["frame"] = 2, ["frames"] = 6, ["fraction"] = 0.4 };
        window.SendTool("job", """{"kind":"scan","wait_seconds":30}""", "c");
        JsonObject step = window.Receive();
        Check(step["event"]?.GetValue<string>() == "progress" && step["conversation"]?.GetValue<string>() == "c"
            && step["tool"]?.GetValue<string>() == "scan" && step["done"]?.GetValue<int>() == 2
            && step["total"]?.GetValue<int>() == 6 && step["fraction"]?.GetValue<double>() == 0.4,
            $"agent_window_hears_scan_progress: {step.ToJsonString()}");
        app.Work = null;
        step = window.Receive();
        Check(step["event"]?.GetValue<string>() == "progress" && step["tool"] is null,
            $"agent_window_hears_the_end: {step.ToJsonString()}");
        Accepted(window.Receive(), "agent_job_answers");

        using AgentTestClient other = app.Connect();
        app.Work = new JsonObject { ["fraction"] = 0.4 };
        other.SendTool("job", """{"kind":"scan","wait_seconds":30}""", null);
        step = other.Receive();
        Check(step["event"]?.GetValue<string>() == "progress" && step["fraction"]?.GetValue<double>() == 0.4,
            $"agent_caller_hears_scan_progress: {step.ToJsonString()}");
        app.Work = null;
        _ = other.Receive();
        Accepted(other.Receive(), "agent_job_answers_the_caller");

        Begin(window, "read", "t", "read");
        Refused(window.Tool("develop_set", $$$$"""{"photos":[{{{{One(1)}}}}],"same":{"set":{"contrast":0.2}}}""", "read"), "read");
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
        window.SendTool("library_edit", $$$"""{"action":"trash_files","photos":[{{{One(1)}}}]}""", "auto");
        JsonObject trash = window.Receive();
        AnswerApproval(window, trash, allow: false, expectOk: false);
        Check(trash["detail"]?.GetValue<string>().Split(", ").Length == 2,
            $"agent_trash_names_the_copies: {trash.ToJsonString()}");
        window.SendTool("library_edit", $$$"""{"action":"remove_from_library","photos":[{{{One(2)}}}]}""", "auto");
        AnswerApproval(window, window.Receive(), allow: false, expectOk: false);
        Check(app.FrameCount == 3, "agent_automatic_still_asks_before_losing_a_photo");

        Begin(window, "ask", "t", "ask");
        string roll = app.OnUi(() => app.Library.CreateRoll("Roll", FilmType.ColorNegative, []))!;
        foreach ((string arguments, string expected) in new[]
        {
            ("""{"action":"import","paths":["C:/scans/a.tif","C:/scans/b.tif"]}""", "a.tif, b.tif"),
            ($$$"""{"action":"rename_roll","roll":"{{{AgentPhotoIndex.Reference(roll)}}}","name":"Summer"}""", "Roll → Summer"),
        })
        {
            window.SendTool("library_edit", arguments, "ask");
            JsonObject asked = window.Receive();
            AnswerApproval(window, asked, allow: false, expectOk: false);
            Check(asked["detail"]?.GetValue<string>() == expected, $"agent_approval_names_the_target: {asked.ToJsonString()}");
        }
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
        Check(app.Exports.Count == 2 &&
              app.Exports[0] is { Order: { PrintLayout: false, Quick: false }, Photos.Length: 2 } &&
              app.Exports[1] is { Order: { PrintLayout: true, Quick: true }, Photos.Length: 1 },
              "agent_export_uses_the_selection");

        ShellPreferences before = app.Current;
        Accepted(client.Tool("export",
            $$$"""{"action":"export","photos":[{{{One(1)}}}],"recipe":"Web","settings":{"format":"jpeg","jpeg_quality":0.5,"sequence_start":7}}"""),
            "agent_one_time_export");
        Accepted(client.Tool("export",
            $$$"""{"action":"quick_export","photos":[{{{One(1)}}}],"quick_settings":{"long_edge":900}}"""), "agent_one_time_quick_export");
        Check(app.Exports[2].Order.Settings is { Format: Negaflow.Interop.DevelopExportFormat.Jpeg8, JpegQuality: 0.5, SequenceStart: 7, Dpi: 150 } &&
              app.Exports[3].Order.QuickSettings.LongEdge == 900, "agent_one_time_settings_reach_the_export");
        Check(app.Current.Export == before.Export && app.Current.QuickExport == before.QuickExport,
            "agent_one_time_settings_do_not_stay");
        Refused(client.Tool("export", $$$"""{"action":"quick_export","photos":[{{{One(1)}}}],"settings":{"dpi":72}}"""), "quick_settings");
        Refused(client.Tool("export", $$$"""{"action":"export","photos":[{{{One(1)}}}],"quick_settings":{"dpi":72}}"""), "takes settings");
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
        Check(new[] { 0, 30, 150, 1_200 }.Select(dpi => before.AtExportDpi(dpi).Dpi).SequenceEqual([300, 72, 150, 600]),
            "print_sheet_resolution_is_limited");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"nope":1}""")!), "unknown print setting nope");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"package":{"contactRows":9999}}""")!), "package.contactRows");
        ThrowsAgent(() => AgentPrintTool.Merge(before, JsonNode.Parse("""{"layout":"nope"}""")!), "wrong value");
    }

    private static void VerifyViewWaitsForRendering()
    {
        using ManualResetEventSlim gate = new(false);
        using AgentTestApp app = new(new ThumbnailLifecycleTests.PixelExporter((_, _) => gate.Wait()));
        using AgentTestClient client = app.Connect();
        IReadOnlyList<LibraryFrameSnapshot> photos = app.OnUi(() =>
        {
            IReadOnlyList<LibraryFrameSnapshot> frames = [.. app.Library.Frames];
            app.Rendering.Queue(frames);
            app.Rendering.Queue([frames[0]]);
            return frames;
        });
        List<string> reports = [];
        app.OnUi(() => app.Rendering.WaitUntilRenderedAsync(
            photos, TimeSpan.FromMilliseconds(100), step => reports.Add(step.ToJsonString()), CancellationToken.None))
            .GetAwaiter().GetResult();
        Check(app.OnUi(() => app.Rendering.Pending) == 3, "agent_counts_each_photo_once");
        Check(reports.SequenceEqual(["""{"tool":"develop_set","done":0,"total":3}""", "{}"]),
            $"agent_wait_reports_progress: {string.Join(' ', reports)}");

        client.SendTool("photo_view", $$$"""{"photos":[{{{One(1)}}},{{{One(2)}}}]}""");
        gate.Set();
        JsonObject look = client.Receive();
        Check(Ok(look) && look["body"]?["photos"]?.AsArray() is { Count: 2 } seen &&
              seen.All(photo => photo!["median_rgb"]!.AsArray().Count == 3 && photo["rendering"] is null),
              $"agent_look_measures_each_photo: {look.ToJsonString()}");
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
