using System.Text.Json;
using static Negaflow.Shell.UnitTests.TestAssert;

namespace Negaflow.Shell.UnitTests;

internal static class ScannerPluginInfraredTests
{
    // 적외선만 실패한 결과는 사유가 있을 때만 컬러를 받아들입니다.
    public static void Run()
    {
        string output = Path.Combine(Path.GetTempPath(), "negaflow-ir", "scan.tiff");
        var area = new ScannerPluginScanArea(0, 0, 36, 24);
        var wire = new ScannerPluginClient.ScanWire(
            2, Guid.NewGuid(), "dev0", 3600, 16, "color", "colorNegative",
            Preview: false, MultiExposure: false, Infrared: true,
            BrightnessAdjustment: null, ContrastAdjustment: null,
            area, HardwareExposureTime: null, OutputRawTiff: true,
            CapabilityToken: null, output);

        Check(Accepts(wire, "Infrared pass failed: lamp", out string? reason) &&
              reason == "Infrared pass failed: lamp",
            "scanner_plugin_keeps_the_color_scan_when_infrared_failure_is_explained");
        Check(!Accepts(wire, null, out _),
            "scanner_plugin_rejects_a_silently_dropped_infrared_channel");
    }

    private static bool Accepts(
        ScannerPluginClient.ScanWire wire, string? failure, out string? reported)
    {
        using JsonDocument result = JsonDocument.Parse(JsonSerializer.Serialize(
            new Dictionary<string, object?>
            {
                ["path"] = wire.OutputPath,
                ["width"] = 640,
                ["height"] = 480,
                ["resolutionDPI"] = wire.ResolutionDpi,
                ["bitDepth"] = wire.BitDepth,
                ["hasInfrared"] = false,
                ["infraredFailure"] = failure,
                ["appliedOptions"] = new Dictionary<string, object?>
                {
                    ["deviceID"] = wire.DeviceId,
                    ["resolutionDPI"] = wire.ResolutionDpi,
                    ["bitDepth"] = wire.BitDepth,
                    ["colorMode"] = wire.ColorMode,
                    ["filmType"] = wire.FilmType,
                    ["scanArea"] = wire.ScanArea,
                    ["infrared"] = false,
                    ["multiExposure"] = false,
                    ["hardwareExposureTime"] = null,
                    ["brightnessAdjustment"] = null,
                    ["contrastAdjustment"] = null,
                    ["outputRawTIFF"] = true,
                },
            }));
        return ScannerScanCodec.TryValidateV2Result(
            result.RootElement, wire, out _, out _, out _, out _, out reported);
    }
}
