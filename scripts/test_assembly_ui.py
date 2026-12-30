#!/usr/bin/env python3
"""Run source QML contracts with the native timeline item; no app rebuild needed."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--input", default="apps/desktop/tests/qml", help="Focused QML test file or directory")
parser.add_argument("--native", action="store_true", help="Use the platform GPU renderer for icon color checks")
parser.add_argument("--build-dir", type=Path, help="CMake directory for the small Qt Quick test runner")
args = parser.parse_args()

root = Path(__file__).resolve().parents[1]
build = (args.build_dir or root.parent / ".wave-local-build/qml-contracts").resolve()
subprocess.run(["cmake", "--preset", "desktop-dev", "-B", build], cwd=root, check=True)
subprocess.run(["cmake", "--build", build, "--target", "wave-qml-contract-runner"], check=True)
runner = build / "apps/desktop" / ("wave-qml-contract-runner.exe" if os.name == "nt" else "wave-qml-contract-runner")
with tempfile.TemporaryDirectory(prefix="echo-qml-contract-") as temporary:
    module = Path(temporary) / "EchoDesktop"
    module.mkdir()
    entries = ["module EchoDesktop", "singleton Theme 0.1 Theme.qml", "singleton SoundSemantics 0.1 SoundSemantics.qml"]
    for name in ["IndependentEditorHome.qml", "WaveSourceRail.qml", "EchoWindowChrome.qml", "EchoWorkspaceTab.qml", "MainTitleBar.qml", "IndependentTitleBar.qml", "WaveAssistantModelPicker.qml", "EchoButton.qml", "EchoMenu.qml", "EchoMenuItem.qml", "EchoMenuSeparator.qml", "EchoIconButton.qml", "EchoToolTip.qml", "Theme.qml", "SoundSemantics.qml", "WaveformView.qml", "SoundAssemblyClip.qml", "SoundGainEnvelope.qml", "SoundAutomation.js", "SoundAssemblyEditing.js", "SoundAssemblySelection.js", "EchoIcon.qml", "EchoComboBox.qml", "SpectralEditing.js", "NoiseProfileEditing.js", "NoiseReductionPanel.qml", "EchoSegmentedControl.qml", "SpectrogramView.qml", "SpectralRepairSurface.qml", "SoundAdjustmentDraft.qml", "SoundEditorTimeline.qml", "TimeRangeDialog.qml", "Timecode.js", "SourceEditTimeline.qml", "SourceRegionInspector.qml", "EffectMaskEditor.qml", "EchoValueSpinBox.qml", "SoundAssemblyInspector.qml", "AssemblyMixInspector.qml", "AssemblyLoudnessPanel.qml", "EffectCatalog.qml", "EffectCatalogPopup.qml", "SoundDuckingPanel.qml", "EchoTimeSpinBox.qml", "EchoParameterSlider.qml", "EchoSwitch.qml", "EchoStereoMeter.qml", "SoundAssemblyTrack.qml", "SoundAssemblyRuler.qml", "EchoTextField.qml", "SoundAssemblyMarkers.qml", "SoundAssemblyMarkerLane.qml", "SoundTranscriptPanel.qml", "TranscriptExportMenu.qml", "SoundTranscriptEditing.js", "SourceEditRanges.js", "EchoCheckBox.qml", "SoundClickRepairPanel.qml", "ClickRepairEditing.js", "SourceDisclosure.js", "SourceDisclosureBadge.qml", "SourceDisclosureDialog.qml", "GeneratedNarrationDialog.qml", "GeneratedAudioDialog.qml", "GeneratedMaterialMenu.qml", "GeneratedSoundMaterialDialog.qml", "SoundSourceBrowser.qml", "SoundSourceSearch.js", "SoundPlaybackSource.qml", "UnsavedEditDialog.qml", "AssemblyHistoryDialog.qml", "AssemblyVersionComparison.js", "MemoryInfoDialog.qml", "MemoryInfoSection.qml", "InspectorSection.qml", "AudioExportSettings.qml", "SoundExportDialog.qml", "AssemblyExportDialog.qml", "AudioStreamImportDialog.qml"]:
        source = root / "apps/desktop/qml" / name
        contents = source.read_text()
        icon_prefix = "qrc:/EchoDesktop/icons/"
        if icon_prefix in contents:
            # Source-only tests have no compiled QRC; use the same icon files.
            (module / name).write_text(contents.replace(icon_prefix, (root / "apps/desktop/icons").as_uri() + "/"))
        else:
            (module / name).symlink_to(source)
        if name.endswith(".qml") and name not in ("Theme.qml", "SoundSemantics.qml"):
            entries.append(f"{Path(name).stem} 0.1 {name}")
    (module / "qmldir").write_text("\n".join(entries) + "\n")
    environment = dict(os.environ, QT_QUICK_CONTROLS_STYLE="Basic", QT_QPA_PLATFORM="offscreen", QSG_RHI_BACKEND="software", QT_QUICK_BACKEND="software")
    if args.native:
        environment.pop("QT_QUICK_BACKEND", None)
        environment.pop("QSG_RHI_BACKEND", None)
        environment.pop("QT_QPA_PLATFORM", None)
    raise SystemExit(subprocess.call([runner, "-input", str(root / args.input), "-import", temporary], env=environment))
