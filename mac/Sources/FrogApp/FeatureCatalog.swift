import FrogCore
import WritingFeature
import ExplainFeature
import DictationFeature
import CommandBarFeature
import ShortcutsFeature
import ClipboardFeature
import WindowSwitcherFeature
import WindowManagementFeature
import SystemMonitorFeature
import LLMUsageFeature
import StayAwakeFeature
import HiddenBarFeature
import ScreenshotsFeature
import AppCleanerFeature
import PhoneFeature

/// Every feature in this build, in sidebar order within each group.
@MainActor
enum FeatureCatalog {
    static let all: [any Feature.Type] = [
        WritingFeature.self, ExplainFeature.self, DictationFeature.self,
        CommandBarFeature.self, ShortcutsFeature.self, ClipboardFeature.self,
        WindowSwitcherFeature.self, WindowManagementFeature.self,
        SystemMonitorFeature.self, LLMUsageFeature.self, StayAwakeFeature.self, HiddenBarFeature.self,
        ScreenshotsFeature.self, AppCleanerFeature.self, PhoneFeature.self,
    ]
}
