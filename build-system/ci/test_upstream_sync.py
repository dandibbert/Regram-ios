"""Offline tests for build-system/check-upstream-sync.py."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    'check_upstream_sync',
    ROOT / 'build-system/check-upstream-sync.py',
)
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)


def git(repo: Path, *args: str):
    res = subprocess.run(
        ['git', '-C', str(repo), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise AssertionError(f'git {" ".join(args)} failed: {res.stderr}')
    return res.stdout


class UpstreamSyncCheckerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name)
        git(self.repo, 'init')
        git(self.repo, 'config', 'user.name', 'Test User')
        git(self.repo, 'config', 'user.email', 'test@example.com')

        self._write(
            'submodules/TextSelectionNode/Sources/TextSelectionNode.swift',
            """
            public enum TextSelectionAction {
                case copy
                case share
                case lookup
                case speak
                case translate
                case quote
                case rgAddToMessageFilter // MARK: Regram
            }
            """,
        )
        self._write(
            'submodules/GalleryUI/Sources/RecognizedTextSelectionNode.swift',
            """
            public enum RecognizedTextSelectionAction {
                case copy
                case share
                case lookup
                case speak
                case translate
            }
            """,
        )
        self._write(
            'submodules/Postbox/Sources/MessageTags.swift',
            """
            public struct MessageTags: OptionSet {
                public static let unseenPersonalMessage = MessageTags(rawValue: 1)
            }
            """,
        )
        self._write(
            'submodules/Postbox/Sources/Notice.swift',
            """
            public enum ChatListNotice {
                case upgrade
                case setup
                case premium
            }
            """,
        )
        self._write(
            'submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift',
            """
            public protocol PeerInfoScreen {
                func makeHeader()
            }
            """,
        )
        self._write(
            'submodules/TelegramUI/Components/Chat/ChatInputTextNode/Sources/ChatRichTextInputNode.swift',
            """
            public protocol ChatRichTextInputNode {
                func existingMethod()
            }
            """,
        )
        self._write(
            'Reza/RGChatHistoryProcessing/Sources/Mentions.swift',
            """
            import Postbox
            func check(_ tags: MessageTags) -> Bool {
                return tags.contains(.unseenPersonalMessage)
            }
            """,
        )
        self._write(
            'Reza/RGWebTranslation/Sources/Script.swift',
            '''
            public enum RGWebTranslationScript {
                public static let js = #"""
                let allowed = false;
                allowed = true;
                """#
            }
            ''',
        )
        git(self.repo, 'add', '.')
        git(self.repo, 'commit', '-m', 'base')
        self.base_sha = git(self.repo, 'rev-parse', 'HEAD').strip()

    def _write(self, rel: str, content: str):
        path = self.repo / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        lines = content.lstrip('\n').splitlines()
        min_indent = min((len(l) - len(l.lstrip()) for l in lines if l.strip()), default=0)
        dedented = '\n'.join(l[min_indent:] if len(l) >= min_indent else l for l in lines) + '\n'
        path.write_text(dedented)

    def _run_checker(self):
        regram_files = CHECKER.iter_regram_swift_files(self.repo)
        regram_enums, siblings = CHECKER.collect_regram_enums_and_siblings(self.repo, regram_files)
        signals = CHECKER.extract_upstream_signals(self.repo, self.base_sha, 'HEAD', f'{self.base_sha}..HEAD')
        findings = []
        findings.extend(CHECKER.check_enum_switches(self.repo, regram_enums, siblings, regram_files, signals))
        findings.extend(CHECKER.check_regram_files(self.repo, regram_files, signals))
        return findings

    def test_catches_real_sync_regressions_and_ignores_clean_siblings(self):
        self._write(
            'submodules/TelegramUI/Sources/SharedAccountContext.swift',
            """
            import TextSelectionNode
            func perform(_ action: TextSelectionAction) {
                switch action {
                case .copy: break
                case .share: break
                case .lookup: break
                case .speak: break
                case .translate: break
                case .quote: break
                }
            }
            """,
        )
        self._write(
            'submodules/GalleryUI/Sources/ChatImageGalleryItem.swift',
            """
            import TextSelectionNode
            func performOCR(_ action: RecognizedTextSelectionAction) {
                switch action {
                case .copy: break
                case .share: break
                case .lookup: break
                case .speak: break
                case .translate: break
                }
            }
            """,
        )
        self._write(
            'submodules/Postbox/Sources/MessageTags.swift',
            """
            public struct MessageTags: OptionSet {
            }
            """,
        )
        self._write(
            'submodules/Postbox/Sources/Notice.swift',
            """
            public enum ChatListNotice {
                case upgrade
                case setup
                case premium
                case newBanner
            }
            """,
        )
        self._write(
            'Reza/RGChatHistoryProcessing/Sources/NoticeHandler.swift',
            """
            import Postbox
            func handle(_ notice: ChatListNotice) {
                switch notice {
                case .upgrade: break
                case .setup: break
                case .premium: break
                }
            }
            """,
        )
        self._write(
            'submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/Sources/PeerInfoScreen.swift',
            """
            public protocol PeerInfoScreen {
                func makeHeader()
                var tabBarItemContextActionRawUIView: AnyObject? { get }
            }
            """,
        )
        self._write(
            'Reza/RGSettingsUI/Sources/MyProfileScreen.swift',
            """
            import PeerInfoScreen
            final class MyProfileScreen: PeerInfoScreen {
                func makeHeader() {}
            }
            """,
        )
        self._write(
            'submodules/TelegramUI/Components/Chat/ChatInputTextNode/Sources/ChatRichTextInputNode.swift',
            """
            public protocol ChatRichTextInputNode {
                func existingMethod()
                func setTransientTextColors()
            }
            public extension ChatRichTextInputNode {
                func setTransientTextColors() {}
            }
            """,
        )
        self._write(
            'Reza/RGSettingsUI/Sources/MyRichInput.swift',
            """
            import ChatInputTextNode
            final class MyRichInput: ChatRichTextInputNode {
                func existingMethod() {}
            }
            """,
        )
        self._write(
            'submodules/TelegramUI/Sources/ChatController.swift',
            """
            // MARK: Regram
            func updateLook() {
                let presentationData = 1
                var shadowMe = 2
                shadowMe = 3
                var presentationDataCopy = presentationData
                if presentationDataCopy > 0 {
                    presentationData = 4
                }
                _ = shadowMe
            }
            """,
        )
        self._write(
            'Reza/RGCinemaUI/Sources/PopTest.swift',
            """
            func pop(_ nav: AnyObject?) {
                nav?.popViewController(animated: true)
                _ = nav?.popViewController(animated: false)
            }
            """,
        )
        git(self.repo, 'add', '.')
        git(self.repo, 'commit', '-m', 'upstream sync simulation')

        findings = self._run_checker()
        by_cat = [(f.category, f.path, f.line) for f in findings]

        self.assertIn(('enum-switch-missing-regram-case', 'submodules/TelegramUI/Sources/SharedAccountContext.swift', 3), by_cat)
        self.assertNotIn('submodules/GalleryUI/Sources/ChatImageGalleryItem.swift', [f.path for f in findings])
        self.assertIn(('enum-switch-missing-upstream-case', 'Reza/RGChatHistoryProcessing/Sources/NoticeHandler.swift', 3), by_cat)
        self.assertIn(('removed-upstream-symbol', 'Reza/RGChatHistoryProcessing/Sources/Mentions.swift', 3), by_cat)
        self.assertIn(('protocol-missing-requirement', 'Reza/RGSettingsUI/Sources/MyProfileScreen.swift', 2), by_cat)
        self.assertNotIn('Reza/RGSettingsUI/Sources/MyRichInput.swift', [f.path for f in findings])
        self.assertIn(('reassigned-let', 'submodules/TelegramUI/Sources/ChatController.swift', 8), by_cat)
        self.assertNotIn('Reza/RGWebTranslation/Sources/Script.swift', [f.path for f in findings])
        self.assertEqual(
            [f.line for f in findings if f.category == 'unused-popviewcontroller'],
            [2],
        )


if __name__ == '__main__':
    unittest.main()
