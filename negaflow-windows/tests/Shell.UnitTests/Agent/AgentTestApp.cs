using System.Collections.Concurrent;
using System.IO.Pipes;
using System.Text;
using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Interop;
using Negaflow.Shell.Agent;
using Negaflow.Shell.Develop;
using Negaflow.Shell.Library;
using Negaflow.Shell.Print;
using Negaflow.Shell.Storage;
using static Negaflow.Shell.UnitTests.DevelopTestResults;
using static Negaflow.Shell.UnitTests.TestFrameFactory;

namespace Negaflow.Shell.UnitTests.Agent;

/// <summary>화면 스레드 하나를 흉내 냅니다. 도구의 await 뒤도 이 스레드로 돌아옵니다.</summary>
internal sealed class UiThread : SynchronizationContext, IUiDispatcher, IDisposable
{
    private readonly BlockingCollection<Action> work = [];
    private readonly Thread thread;

    public UiThread()
    {
        thread = new Thread(() =>
        {
            SetSynchronizationContext(this);
            foreach (Action action in work.GetConsumingEnumerable())
            {
                action();
            }
        }) { IsBackground = true };
        thread.Start();
    }

    public bool HasThreadAccess => Thread.CurrentThread == thread;

    public bool TryEnqueue(Action callback)
    {
        if (work.IsAddingCompleted)
        {
            return false;
        }
        work.Add(callback);
        return true;
    }

    public override void Post(SendOrPostCallback d, object? state) => TryEnqueue(() => d(state));

    public T Run<T>(Func<T> action)
    {
        TaskCompletionSource<T> done = new(TaskCreationOptions.RunContinuationsAsynchronously);
        TryEnqueue(() =>
        {
            try { done.SetResult(action()); }
            catch (Exception error) { done.SetException(error); }
        });
        return done.Task.GetAwaiter().GetResult();
    }

    public void Dispose()
    {
        work.CompleteAdding();
        thread.Join();
    }
}

/// <summary>사진 세 장짜리 라이브러리와 화면 대역에 진짜 제어 통로를 붙입니다.</summary>
internal sealed class AgentTestApp : IAgentApplication, IAgentWorkspace, IAgentPreferences, IAgentPresets,
    IAgentExporter, IAgentScanner, IAgentImages, IDisposable
{
    private readonly string root = Path.Combine(Path.GetTempPath(), "negaflow-agent-" + Guid.NewGuid().ToString("N"));
    private readonly UiThread ui = new();
    private readonly AgentControlServer server;
    private readonly string pipeName = "negaflow-agent-test-" + Guid.NewGuid().ToString("N");
    private readonly ThumbnailService? thumbnails;
    private ShellPreferences preferences = new();

    public AgentTestApp(IDevelopExporter? thumbnailExporter = null)
    {
        var roots = StorageRootResolver.ResolveForTests(root).Roots!;
        using (CatalogSession seed = CatalogSession.Open(roots).Session!)
        {
            seed.Write(new CatalogSnapshot(null, new Dictionary<CatalogEntityTable, IReadOnlyList<CatalogEntityRow>>
            {
                [CatalogEntityTable.Frames] =
                [
                    .. Enumerable.Range(1, 3).Select(index => new CatalogEntityRow(
                        Id(index), FrameRecord(Id(index), $"source-{index}.tif", exposure: 0, scanIndex: index))),
                ],
            }));
        }
        FakeExporter exporter = new(_ => OkResult());
        Library = ui.Run(() =>
        {
            LibraryHostService host = new(ui, exporter);
            host.Open(roots);
            return host;
        });
        thumbnails = thumbnailExporter is null ? null : new ThumbnailService(
            thumbnailExporter, new ThumbnailLifecycleTests.PixelCodec(), ui, Path.Combine(root, "thumbnails"));
        Rendering = new AgentRendering(Library, thumbnails);
        server = ui.Run(() => new AgentControlServer(
            this,
            Library,
            AgentToolbox.Create(
                new AgentSurroundings(
                    Library, this, this, this, this, this, this,
                    Rendering,
                    new AutoAdjustCoordinator(exporter, ui),
                    new GrainMendDetectCoordinator(exporter, ui),
                    new ToneLimits(5, 1, 2, 0, 1),
                    new NegativeLimits(0.001f, 1)),
                new AgentPhotoIndex(Library, this)),
            ui,
            pipeName));
        server.Start();
    }

    public LibraryHostService Library { get; }

    public AgentRendering Rendering { get; }

    public T OnUi<T>(Func<T> action) => ui.Run(action);

    /// <summary>앞 여덟 글자가 서로 다른 GUID 꼴.</summary>
    public static string Id(int index) => $"{index:D8}-0000-4000-8000-000000000000";

    public static string Reference(int index) => AgentPhotoIndex.Reference(Id(index));

    public LibraryFrameSnapshot Frame(int index) => ui.Run(() => Library.Frames.Single(frame => frame.Id == Id(index)));

    public int FrameCount => ui.Run(() => Library.Frames.Count);

    public AgentTestClient Connect() => new(pipeName);

    public List<(AgentExportOrder Order, string[] Photos)> Exports { get; } = [];

    // 화면 대역
    public WorkspaceModule Tab { get; set; } = WorkspaceModule.Library;

    public bool IsLibraryReady => true;

    public bool HasScanner => false;

    public bool DevelopsImports => false;

    public string Message => string.Empty;

    public string? Error => null;

    public IReadOnlyList<string> Shown { get; set; } = [];

    public void Select(IReadOnlyList<string> frameIds) =>
        Library.SetSelection(frameIds, frameIds.Count > 0 ? frameIds[0] : null);

    public void FramesChanged()
    {
    }

    public bool Undo(bool redo) => (redo ? Library.Redo() : Library.Undo()) is not null;

    public ShellPreferences Current => preferences;

    public void UpdateExport(Func<ExportSettings, ExportSettings> update) =>
        preferences = (preferences with { Export = update(preferences.Export) }).Normalize();

    public void UpdateQuickExport(Func<QuickExportSettings, QuickExportSettings> update) =>
        preferences = (preferences with { QuickExport = update(preferences.QuickExport) }).Normalize();

    public void UpdateBackup(Func<LibraryBackupSettings, LibraryBackupSettings> update) =>
        preferences = preferences with { Backup = update(preferences.Backup) };

    public void UpdateRecipes(Func<ExportRecipeLibrary, ExportRecipeLibrary> update) =>
        preferences = preferences with { ExportRecipes = update(preferences.ExportRecipes) };

    public void UpdateSoftProof(Func<SoftProofPreferences, SoftProofPreferences> update) =>
        preferences = preferences with { SoftProof = update(preferences.SoftProof) };

    public void UpdatePrint(Func<PrintPreferences, PrintPreferences> update) =>
        preferences = preferences with { Print = update(preferences.Print) };

    public IReadOnlyList<PrintLayoutTemplate> PrintTemplates => [];

    public bool SavePrintTemplate(string name) => false;

    public bool DeletePrintTemplate(Guid id) => false;

    public IReadOnlyList<DevelopUserPreset> All => [];

    public DevelopUserPreset? Save(LibraryFrameSnapshot photo, string name) => null;

    public bool Delete(Guid id) => false;

    public string NextSnapshotName(LibraryFrameSnapshot photo) => "Snapshot";

    /// <summary>하고 있는 긴 일의 상태. 없으면 쉬는 중입니다.</summary>
    public volatile JsonObject? Work;

    bool IAgentJob.IsRunning => Work is not null;

    JsonNode? IAgentJob.Status => Work is not null ? Work : Exports.Count > 0 ? new JsonObject { ["running"] = false } : null;

    void IAgentExporter.Start(AgentExportOrder order) =>
        Exports.Add((order, [.. Library.SelectedFrames.Select(frame => frame.Id)]));

    public bool Retry() => false;

    public ScanSessionController? Session => null;

    public bool HasPreview => false;

    void IAgentScanner.Start(bool preview)
    {
    }

    public void FindFrames()
    {
    }

    public Task<AgentPixels> RenderAsync(LibraryFrameSnapshot photo, int longEdge, CancellationToken cancellationToken)
    {
        byte[] pixels = new byte[longEdge * (longEdge / 2) * 4];
        Array.Fill(pixels, (byte)128);
        return Task.FromResult(new AgentPixels(pixels, longEdge, longEdge / 2));
    }

    public Task<AgentPixels?> DecodeAsync(byte[] encoded) =>
        Task.FromResult<AgentPixels?>(new AgentPixels(new byte[4 * 4 * 4], 4, 4));

    public Task<byte[]> EncodeJpegAsync(AgentPixels pixels) =>
        Task.FromResult(Encoding.ASCII.GetBytes($"{pixels.Width}x{pixels.Height}"));

    public void AnnounceApplication() => _ = ui.Run(() =>
    {
        server.AnnounceApplication();
        return true;
    });

    public JsonObject Describe() => new() { ["language"] = "ko-KR", ["appearance"] = "dark" };

    public bool AllowsChanges => true;

    public Task<bool> ConfirmAsync(string? action, string detail) => Task.FromResult(false);

    public void Dispose()
    {
        _ = ui.Run(() =>
        {
            server.Dispose();
            Library.Dispose();
            return true;
        });
        thumbnails?.DisposeAsync().AsTask().GetAwaiter().GetResult();
        ui.Dispose();
        try { Directory.Delete(root, recursive: true); }
        catch (IOException) { }
    }
}

/// <summary>플러그인 쪽 끝입니다. 한 줄을 보내고 다음 줄을 받습니다.</summary>
internal sealed class AgentTestClient : IDisposable
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(10);

    private readonly NamedPipeClientStream pipe;
    private readonly StreamReader reader;
    private int next;

    public AgentTestClient(string name)
    {
        pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        pipe.Connect(5_000);
        reader = new StreamReader(pipe, new UTF8Encoding(false));
    }

    public void Send(string line)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(line + "\n");
        pipe.Write(bytes);
        pipe.Flush();
    }

    public JsonObject Receive() =>
        (JsonObject)JsonNode.Parse(reader.ReadLineAsync().WaitAsync(Limit).GetAwaiter().GetResult()!)!;

    public JsonObject Ask(string op, JsonObject? args = null, string? conversation = null)
    {
        SendRequest(op, args, conversation);
        return Receive();
    }

    public void SendRequest(string op, JsonObject? args = null, string? conversation = null, string? name = null, bool? window = null) =>
        Send(new JsonObject
        {
            ["op"] = op, ["id"] = ++next, ["name"] = name, ["args"] = args, ["conversation"] = conversation,
            ["window"] = window,
        }.ToJsonString());

    /// <summary>확인 요청을 받을 대화창으로 등록합니다.</summary>
    public JsonObject HelloAsWindow()
    {
        SendRequest("hello", window: true);
        return Receive();
    }

    /// <summary>기다리는 동안 오는 진행 알림은 건너뜁니다.</summary>
    public JsonObject Tool(string name, string args, string? conversation = null)
    {
        SendTool(name, args, conversation);
        JsonObject message = Receive();
        while (message["event"]?.GetValue<string>() == "progress")
        {
            message = Receive();
        }
        return message;
    }

    public void SendTool(string name, string args, string? conversation = null) =>
        SendRequest("tool", (JsonObject)JsonNode.Parse(args)!, conversation, name);

    public void Dispose()
    {
        reader.Dispose();
        pipe.Dispose();
    }
}
