import AIHarness
import AnyLanguageModel
import Foundation

/// What this build of the harness can do, decided at compile time — like AnyLanguageModel,
/// optional features depend on the Swift compiler, the SDK and package traits:
///
/// | Feature | Compiled when |
/// | --- | --- |
/// | `foundationModels` (kind `apple`) | `canImport(FoundationModels)` (Apple SDK 26+) |
/// | `privateCloudCompute` (kind `apple_pcc`) | `canImport(FoundationModels) && compiler(>=6.4) && !os(tvOS)` |
/// | `mlx` (kind `mlx`) | trait `MLX` (Apple platforms) |
/// | `llama` (kind `llama`) | trait `Llama` (Apple platforms) |
/// | `coreML` (kind `coreml`) | trait `CoreML` (Apple platforms) |
///
/// Everything else compiles everywhere (Swift 6.2+, Linux, macOS, iOS, visionOS). A kind whose feature is
/// missing is simply not served by `AnyLanguageModelModule` (a config using it fails with a clear error).
public enum AIHarnessFeatures {
    public enum Feature: String, Sendable, CaseIterable, Codable {
        case foundationModels = "foundation_models"
        case privateCloudCompute = "private_cloud_compute"
        case mlx
        case llama
        case coreML = "coreml"
        /// Compiled with Swift 6.4 or later.
        case swift6_4 = "swift_6_4"
    }

    public static let compiled: Set<Feature> = {
        var features: Set<Feature> = []
#if canImport(FoundationModels)
        features.insert(.foundationModels)
#endif
#if canImport(FoundationModels) && compiler(>=6.4) && !os(tvOS)
        features.insert(.privateCloudCompute)
#endif
#if MLX
        features.insert(.mlx)
#endif
#if Llama
        features.insert(.llama)
#endif
#if CoreML
        features.insert(.coreML)
#endif
#if compiler(>=6.4)
        features.insert(.swift6_4)
#endif
        return features
    }()

    public static func isCompiled(_ feature: Feature) -> Bool { compiled.contains(feature) }

    /// The optional kinds this build serves (in addition to the HTTP ones, always compiled).
    public static var optionalKinds: [AIProviderKind] {
        var kinds: [AIProviderKind] = []
        if isCompiled(.privateCloudCompute) { kinds.append(.applePCC) }
        if isCompiled(.mlx) { kinds.append(.mlx) }
        if isCompiled(.llama) { kinds.append(.llama) }
        if isCompiled(.coreML) { kinds.append(.coreML) }
        return kinds
    }
}
