using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]

namespace NaviApps.DesktopActions;

[StructLayout(LayoutKind.Sequential)]
internal unsafe struct DesktopActionsJsonView
{
    internal uint Code, HasVersion;
    internal long Version;
    internal byte* Data;
    internal nuint Length;
}

internal static unsafe partial class Native
{
    private const string Library = "desktop_actions_ffi";
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    internal static byte[] EncodeUtf8(string json)
    {
        try { return StrictUtf8.GetBytes(json); }
        catch (EncoderFallbackException) { throw InvalidUnicode(); }
    }

    // System.Text.Json replaces unpaired UTF-16 surrogates by default. Preserve the
    // caller's target identity by rejecting strings that cannot be sent to Rust exactly.
    internal static string? ValidateText(string? value)
    {
        if (value is null) return null;
        try { _ = StrictUtf8.GetByteCount(value); }
        catch (EncoderFallbackException) { throw InvalidUnicode(); }
        return value;
    }

    private static ActionDataException InvalidUnicode() =>
        new(ActionDataError.InvalidData, "Action data contains an unpaired Unicode surrogate.", null);

    private static void EnsureAbi()
    {
        if (Version() != 8) throw new InvalidOperationException("Unsupported native DesktopActions ABI.");
    }
    internal static JsonElement ReadCatalog() { EnsureAbi(); return ReadElement(Catalog()); }
    internal static JsonElement EvaluateTextInput(ReadOnlySpan<byte> bytes)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(TextInputEvaluate(data, (nuint)bytes.Length));
    }
    private static JsonHandle Canonical(ReadOnlySpan<byte> bytes, bool envelope)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return Normalize(data, (nuint)bytes.Length, envelope ? 1u : 0u);
    }
    internal static JsonElement ReadAction(ReadOnlySpan<byte> bytes, bool envelope) => ReadElement(Canonical(bytes, envelope));
    internal static string EncodeEnvelope(ReadOnlySpan<byte> bytes) => ReadText(Canonical(bytes, true));

    private static JsonHandle NormalizeInput(ReadOnlySpan<byte> bytes)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return InputNormalize(data, (nuint)bytes.Length);
    }
    internal static JsonElement ReadInput(ReadOnlySpan<byte> bytes) => ReadElement(NormalizeInput(bytes));
    internal static string EncodeInput(ReadOnlySpan<byte> bytes) => ReadText(NormalizeInput(bytes));

    internal static JsonElement NormalizeInputMetadata(ReadOnlySpan<byte> bytes, bool descriptor)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(InputMetadataNormalize(data, (nuint)bytes.Length, descriptor ? 1u : 0u));
    }
    internal static JsonElement ReadPlan(ReadOnlySpan<byte> bytes, ActionPlatform platform) =>
        ReadInspection(bytes, platform, InspectionMode.ActionPlan);
    internal static JsonElement ReadKindPreflight(ReadOnlySpan<byte> identifier, ActionPlatform platform) =>
        ReadInspection(identifier, platform, InspectionMode.KindMetadata);
    private enum InspectionMode : uint
    {
        ActionPlan = 0,
        KindMetadata = 3,
    }
    private static JsonElement ReadInspection(ReadOnlySpan<byte> bytes, ActionPlatform platform, InspectionMode mode)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(Inspect(data, (nuint)bytes.Length, (uint)platform, mode));
    }
    internal static JsonElement ReadResult(ReadOnlySpan<byte> bytes, uint kind)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(ResultNormalize(data, (nuint)bytes.Length, kind));
    }
    internal static JsonElement CreateError(ReadOnlySpan<byte> bytes)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(ErrorCreate(data, (nuint)bytes.Length));
    }
    internal static JsonElement CreateExecutionReport(ReadOnlySpan<byte> bytes)
    {
        EnsureAbi();
        fixed (byte* data = bytes) return ReadElement(ExecutionReportCreate(data, (nuint)bytes.Length));
    }
    private delegate T JsonReader<T>(ReadOnlySpan<byte> bytes);

    private static JsonElement ReadElement(JsonHandle owner) => Consume(owner, static bytes => JsonElement.Parse(bytes));

    private static string ReadText(JsonHandle owner) => Consume(owner, static bytes => Encoding.UTF8.GetString(bytes));

    private static T Consume<T>(JsonHandle owner, JsonReader<T> read)
    {
        using (owner)
        {
            if (owner.IsInvalid) throw new InvalidOperationException("Native JSON owner is unavailable.");
            var view = View(owner);
            if (view.Data == null) throw new InvalidOperationException("Native JSON bytes are unavailable.");
            var bytes = new ReadOnlySpan<byte>(view.Data, checked((int)view.Length));
            if (view.Code != 0) throw new ActionDataException((ActionDataError)view.Code,
                Encoding.UTF8.GetString(bytes), view.HasVersion == 0 ? null : view.Version);
            // Materialize owned managed data before the foreign view expires.
            return read(bytes);
        }
    }
    [DllImport(Library, EntryPoint = "desktop_actions_abi_version")] private static extern uint Version();
    [DllImport(Library, EntryPoint = "desktop_actions_catalog")] private static extern JsonHandle Catalog();
    [DllImport(Library, EntryPoint = "desktop_actions_text_input_evaluate")] private static extern JsonHandle TextInputEvaluate(byte* data, nuint length);
    [DllImport(Library, EntryPoint = "desktop_actions_action_normalize")] private static extern JsonHandle Normalize(byte* data, nuint length, uint envelope);
    [DllImport(Library, EntryPoint = "desktop_actions_input_normalize")] private static extern JsonHandle InputNormalize(byte* data, nuint length);
    [DllImport(Library, EntryPoint = "desktop_actions_input_metadata_normalize")] private static extern JsonHandle InputMetadataNormalize(byte* data, nuint length, uint kind);
    [DllImport(Library, EntryPoint = "desktop_actions_inspect")] private static extern JsonHandle Inspect(byte* data, nuint length, uint platform, InspectionMode mode);
    [DllImport(Library, EntryPoint = "desktop_actions_result_normalize")] private static extern JsonHandle ResultNormalize(byte* data, nuint length, uint kind);
    [DllImport(Library, EntryPoint = "desktop_actions_error_create")] private static extern JsonHandle ErrorCreate(byte* data, nuint length);
    [DllImport(Library, EntryPoint = "desktop_actions_execution_report_create")] private static extern JsonHandle ExecutionReportCreate(byte* data, nuint length);
    [DllImport(Library, EntryPoint = "desktop_actions_json_view")] private static extern DesktopActionsJsonView View(JsonHandle owner);
    [DllImport(Library, EntryPoint = "desktop_actions_json_destroy")] internal static extern void Destroy(nint owner);
}

internal sealed class JsonHandle : SafeHandleZeroOrMinusOneIsInvalid
{
    public JsonHandle() : base(true) { }
    protected override bool ReleaseHandle() { Native.Destroy(handle); return true; }
}
