//! Process startup: open the Library session, register the desktop backend,
//! playback controller, and UI preferences, then load the Audio Space shell.

#include "assembly_clip_waveform.hpp"
#include "assembly_waveform_controller.hpp"
#include "audio_stream_import_controller.hpp"
#include "batch_export_controller.hpp"
#include "click_analysis_controller.hpp"
#include "clip_speed_controller.hpp"
#include "creative_vfx_presets.hpp"
#include "desktop_backend.hpp"
#include "dialogue_analysis.hpp"
#include "editor_stdio.hpp"
#include "editor_waveform_controller.hpp"
#include "generated_audio_controller.hpp"
#include "impulse_response_controller.hpp"
#include "independent_editor_controller.hpp"
#include "inference_preferences.hpp"
#include "loudness_analysis_controller.hpp"
#include "noise_profile_controller.hpp"
#include "playback_controller.hpp"
#include "render_export_controller.hpp"
#include "rendered_spectral_working_copy_controller.hpp"
#include "rhythm_cue_controller.hpp"
#include "selection_transcription_controller.hpp"
#include "semantic_search_controller.hpp"
#include "sound_assembly_controller.hpp"
#include "spectrogram_preview_controller.hpp"
#include "transcript_export_controller.hpp"
#include "ui_preferences.hpp"
#include "vox_dubbing_controller.hpp"
#include "wave_assistant_controller.hpp"
#include "wave_audio_edit_controller.hpp"
#include "wave_external_mcp_controller.hpp"
#include "wave_recording_controller.hpp"

#if defined(Q_OS_MACOS)
#include "mac_titlebar.hpp"
#include "video_reference_controller.hpp"
#include <QOperatingSystemVersion>
#include <QQuickItem>
#include <QSurfaceFormat>
#endif

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>

#include <cstdlib>
#include <iostream>
#include <memory>
#include <string>
#include <utility>

#include "echo-desktop-bridge/src/lib.rs.h"
#include "rust/cxx.h"

int main(int argc, char* argv[]) {
    for (int index = 1; index < argc; ++index)
        if (std::string_view(argv[index]) == "--editor-stdio")
            return runEditorStdio(argc, argv);
#if defined(Q_OS_MACOS)
    const auto renderBackend = qgetenv("QSG_RHI_BACKEND");
    if (QOperatingSystemVersion::current().majorVersion() == 27
        && (renderBackend.isEmpty() || renderBackend == "metal")) {
        // A visible-to-occluded transition on macOS 27 can leave a vsync-paced
        // Metal frame waiting for a drawable while Qt waits on the GUI thread.
        auto format = QSurfaceFormat::defaultFormat();
        format.setSwapInterval(0);
        QSurfaceFormat::setDefaultFormat(format);
    }
#endif
    QGuiApplication application(argc, argv);
#if defined(Q_OS_MACOS)
    // Match the system UI stack used by the companion apps. Keeping the
    // system family first preserves Latin text and gives Han glyphs the
    // named PingFang faces at the requested weight.
    auto interface_font = QGuiApplication::font();
    auto interface_families = interface_font.families();
    if (!interface_families.contains(QStringLiteral("PingFang SC"))) {
        interface_families.append(QStringLiteral("PingFang SC"));
        interface_font.setFamilies(interface_families);
        QGuiApplication::setFont(interface_font);
    }
#endif
    QGuiApplication::setApplicationName(QStringLiteral("Wave"));
    QGuiApplication::setOrganizationName(QStringLiteral("Wave"));
    qputenv("QT_QUICK_CONTROLS_STYLE", "Basic");
    if (qEnvironmentVariableIsSet("WAVE_DEBUG_TEST_PROFILE"))
        QStandardPaths::setTestModeEnabled(true);
    AssemblyClipWaveform::registerQmlType();
    qmlRegisterUncreatableType<UiPreferences>(
        "EchoDesktop",
        0,
        1,
        "UiPreferences",
        "UiPreferences is created by the host application"
    );
    qmlRegisterUncreatableType<InferencePreferences>(
        "EchoDesktop",
        0,
        1,
        "InferencePreferences",
        "InferencePreferences is created by the host application"
    );

    UiPreferences ui_prefs(application);
    IndependentEditorController independent_editor;
    if (!independent_editor.prepare()) {
        std::cerr << independent_editor.errorText().toStdString() << std::endl;
        QQmlApplicationEngine errorEngine;
        errorEngine.addImportPath(QStringLiteral("qrc:/"));
        ui_prefs.attachEngine(errorEngine);
        errorEngine.rootContext()->setContextProperty(QStringLiteral("uiPrefs"), &ui_prefs);
        errorEngine.rootContext()->setContextProperty(
            QStringLiteral("startupError"),
            independent_editor.errorText()
        );
        errorEngine.loadFromModule("EchoDesktop", "EditorOpenError");
        if (errorEngine.rootObjects().isEmpty())
            return 1;
        return QGuiApplication::exec();
    }
    const std::string catalog = "catalog.sqlite";
    const std::string cache_root = "cache";

    try {
        auto session = echo::desktop::open_editor_session(".");
        const auto& private_session = *session;
        DesktopBackend backend(std::move(session));
        VoxDubbingController vox_dubbing(private_session);
        RhythmCueController rhythm_cue(private_session, backend);
        PlaybackController player;
#if defined(Q_OS_MACOS)
        std::unique_ptr<VideoReferenceController> video_reference;
        if (QGuiApplication::platformName() == QStringLiteral("cocoa"))
            video_reference = std::make_unique<VideoReferenceController>();
#endif
        PlaybackController material_player;
        ClipSpeedController clip_speed(backend);
        PlaybackController candidate_player;
        SoundAssemblyController sound_assembly(backend, player);
        SoundAssemblyController assembly_delivery(backend, player);
        sound_assembly.sharePreparedSourcesWith(assembly_delivery);
        SoundAssemblyController proposal_mix(backend, material_player);
        SoundAssemblyController proposal_impact(backend, material_player);
        proposal_mix.sharePreparedSourcesWith(proposal_impact);
        PlaybackController collaboration_guide_player;
        SoundAssemblyController collaboration_guide(backend, collaboration_guide_player);
        PlaybackController assembly_history_player;
        SoundAssemblyController assembly_history(backend, assembly_history_player);
        AssemblyWaveformController assembly_waveforms(
            QString::fromStdString(catalog),
            QString::fromStdString(cache_root)
        );
        EditorWaveformController editor_waveform(
            QDir::current().absoluteFilePath(backend.catalogPath()),
            QDir::current().absoluteFilePath(backend.cacheRoot())
        );
        LoudnessAnalysisController loudness_analyzer;
        RenderExportController render_exporter(backend);
        RenderedSpectralWorkingCopyController rendered_spectral_working_copy(backend);
        BatchExportController batch_exporter(backend);
        ImpulseResponseController impulse_response_controller(backend);
        CreativeVfxPresets creative_vfx_presets;
        InferencePreferences inference_prefs(echo::desktop::infer_runtime_credential_available());
        SemanticSearchController semantic_search(
            QString::fromStdString(catalog),
            inference_prefs.runtimeEndpoint()
        );
        SelectionTranscriptionController selection_transcription(
            QString::fromStdString(catalog),
            QString::fromStdString(cache_root)
        );
        TranscriptExportController transcript_exporter;
        GeneratedAudioController generated_narration(QString::fromStdString(catalog));
        GeneratedAudioController generated_sound_material(
            QString::fromStdString(catalog),
            nullptr,
            {},
            GeneratedAudioController::Kind::SoundMaterial
        );
        AudioStreamImportController audio_stream_import(
            QFileInfo(QString::fromStdString(catalog)).absolutePath()
        );
        SemanticSearchController material_search(
            QString::fromStdString(catalog),
            inference_prefs.runtimeEndpoint()
        );
        QObject::connect(
            &inference_prefs,
            &InferencePreferences::runtimeEndpointChanged,
            &material_search,
            [&] { material_search.setRuntimeEndpoint(inference_prefs.runtimeEndpoint()); }
        );
        SpectrogramPreviewController spectrogram_preview;
        NoiseProfileController noise_profile;
        ClickAnalysisController click_analysis;
        QObject::connect(
            &inference_prefs,
            &InferencePreferences::runtimeEndpointChanged,
            &semantic_search,
            [&inference_prefs, &semantic_search] {
                semantic_search.setRuntimeEndpoint(inference_prefs.runtimeEndpoint());
            }
        );
        // Wave is an explicit private editor. No Library worker can start here.

        WaveAssistantController wave_assistant(QString::fromStdString(catalog));
        WaveRecordingController wave_recording;
        WaveAudioEditController wave_audio_edit(QString::fromStdString(catalog));
        WaveAudioEditController wave_external_audio_edit(QString::fromStdString(catalog));
        DialogueAnalysis dialogue_analysis;
        WaveExternalMcpController wave_external_mcp;
        QQmlApplicationEngine engine;
        // Qt 6.11's default import paths start at qrc:/qt/qml, while Echo's
        // executable module keeps its generated qmldir at qrc:/EchoDesktop.
        engine.addImportPath(QStringLiteral("qrc:/"));
        engine.rootContext()->setContextProperty(
            QStringLiteral("audioStreamImport"),
            &audio_stream_import
        );
        engine.rootContext()->setContextProperty(QStringLiteral("backend"), &backend);
#if defined(Q_OS_MACOS)
        engine.rootContext()->setContextProperty(
            QStringLiteral("videoReference"),
            video_reference.get()
        );
#else
        engine.rootContext()->setContextProperty(
            QStringLiteral("videoReference"),
            static_cast<QObject*>(nullptr)
        );
#endif
        engine.rootContext()->setContextProperty(QStringLiteral("waveAssistant"), &wave_assistant);
        engine.rootContext()->setContextProperty(QStringLiteral("waveRecording"), &wave_recording);
        engine.rootContext()->setContextProperty(
            QStringLiteral("clipSpeedController"),
            &clip_speed
        );
        engine.rootContext()->setContextProperty(QStringLiteral("waveAudioEdit"), &wave_audio_edit);
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveExternalMcp"),
            &wave_external_mcp
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveExternalAudioEdit"),
            &wave_external_audio_edit
        );
        engine.rootContext()->setContextProperty(QStringLiteral("waveProposalMix"), &proposal_mix);
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveProposalImpact"),
            &proposal_impact
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveCollaborationGuide"),
            &collaboration_guide
        );
        engine.rootContext()->setContextProperty(QStringLiteral("voxDubbing"), &vox_dubbing);
        engine.rootContext()->setContextProperty(QStringLiteral("rhythmCue"), &rhythm_cue);
        engine.rootContext()->setContextProperty(
            QStringLiteral("transcriptExporter"),
            &transcript_exporter
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("assemblyHistoryController"),
            &assembly_history
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("assemblyHistoryPlayer"),
            &assembly_history_player
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("generatedSoundMaterial"),
            &generated_sound_material
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("generatedNarration"),
            &generated_narration
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("selectionTranscription"),
            &selection_transcription
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("materialSearch"),
            &material_search
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentEditor"),
            &independent_editor
        );
        QQmlEngine::setContextForObject(&assembly_waveforms, engine.rootContext());
        engine.rootContext()->setContextProperty(
            QStringLiteral("assemblyWaveforms"),
            &assembly_waveforms
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("editorWaveform"),
            &editor_waveform
        );
        engine.rootContext()->setContextProperty(QStringLiteral("player"), &player);
        engine.rootContext()->setContextProperty(
            QStringLiteral("candidatePlayer"),
            &candidate_player
        );
        engine.rootContext()->setContextProperty(QStringLiteral("noiseProfile"), &noise_profile);
        engine.rootContext()->setContextProperty(QStringLiteral("clickAnalysis"), &click_analysis);
        engine.rootContext()->setContextProperty(
            QStringLiteral("dialogueAnalysis"),
            &dialogue_analysis
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveDialogueFixture"),
            QJsonDocument::fromJson(qgetenv("WAVE_DEBUG_DIALOGUE_FIXTURE")).toVariant()
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("materialPlayer"),
            &material_player
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("soundAssemblyController"),
            &sound_assembly
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("assemblyDeliveryController"),
            &assembly_delivery
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("loudnessAnalyzer"),
            &loudness_analyzer
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("renderExporter"),
            &render_exporter
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("renderedSpectralWorkingCopy"),
            &rendered_spectral_working_copy
        );
        engine.rootContext()->setContextProperty(QStringLiteral("batchExporter"), &batch_exporter);
        engine.rootContext()->setContextProperty(
            QStringLiteral("impulseResponseController"),
            &impulse_response_controller
        );
        engine.rootContext()->setContextProperty(QStringLiteral("uiPrefs"), &ui_prefs);
        engine.rootContext()->setContextProperty(
            QStringLiteral("creativeVfxPresets"),
            &creative_vfx_presets
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("inferencePrefs"),
            &inference_prefs
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("semanticSearch"),
            &semantic_search
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("spectrogramPreview"),
            &spectrogram_preview
        );
        ui_prefs.attachEngine(engine);
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveAudioEditValidation"),
            qEnvironmentVariable("WAVE_DEBUG_AUDIO_EDIT_KIND")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveAssistantValidation"),
            qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_PROVIDER")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveAssistantTestModel"),
            qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_MODEL")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveAssistantTestEffort"),
            qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_EFFORT")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveAssistantTestCase"),
            qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_CASE")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveDebugLaunchMillis"),
            qEnvironmentVariable("WAVE_DEBUG_INTERVIEW_START_MILLIS").toLongLong()
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveVoxValidationPhase"),
            qEnvironmentVariable("WAVE_DEBUG_VOX_PHASE")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("waveVoxValidationMode"),
            qEnvironmentVariable("WAVE_DEBUG_VOX_MODE")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentSmokeRoot"),
            qEnvironmentVariable("ECHO_DEBUG_INDEPENDENT_ROOT")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentSmokeReopen"),
            qEnvironmentVariableIsSet("ECHO_DEBUG_INDEPENDENT_REOPEN")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentHandoffValidation"),
            qEnvironmentVariableIsSet("ECHO_DEBUG_TOOL_HANDOFF")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentAiValidation"),
            qEnvironmentVariableIsSet("ECHO_DEBUG_EDITOR_AI")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentClickValidation"),
            qEnvironmentVariableIsSet("ECHO_DEBUG_CLICK_REPAIR")
        );
        engine.rootContext()->setContextProperty(
            QStringLiteral("independentDisclosureValidation"),
            qEnvironmentVariableIsSet("ECHO_DEBUG_SOURCE_DISCLOSURE")
        );
        engine.loadFromModule("EchoDesktop", "IndependentEditor");
        if (!engine.rootObjects().isEmpty() && independent_editor.independent()
            && !independent_editor.initialFiles().isEmpty()) {
            QList<QUrl> inputs;
            for (const auto& path : independent_editor.initialFiles())
                inputs.append(QUrl::fromLocalFile(path));
            auto* shell = engine.rootObjects().first();
            QTimer::singleShot(0, shell, [shell, inputs] {
                QMetaObject::invokeMethod(
                    shell,
                    "importAudioFiles",
                    Q_ARG(QVariant, QVariant::fromValue(inputs))
                );
            });
        }
        if (engine.rootObjects().isEmpty()) {
            std::cerr << "Wave QML shell failed to load" << std::endl;
            return 1;
        }
#if defined(Q_OS_MACOS)
        QObject* const root_object = engine.rootObjects().first();
        auto* const title_toolbar =
            root_object->findChild<QQuickItem*>(QStringLiteral("titleToolBar"));
        installMacTitleBarAlignment(qobject_cast<QQuickWindow*>(root_object), title_toolbar);
#endif
        if (!independent_editor.initialVoxClip().isEmpty()) {
            auto* shell = engine.rootObjects().first();
            const QUrl result = QUrl::fromLocalFile(independent_editor.initialVoxClip());
            QTimer::singleShot(0, shell, [shell, result] {
                QMetaObject::invokeMethod(shell, "openVoxResult", Q_ARG(QUrl, result));
            });
        }
        // Optional fixture-driven independent editor workflow.
        if (independent_editor.independent()
            && qEnvironmentVariableIsSet("ECHO_DEBUG_INDEPENDENT_REPORT")
            && !engine.rootObjects().isEmpty()) {
            const QString reportPath = qEnvironmentVariable("ECHO_DEBUG_INDEPENDENT_REPORT");
            QObject* root = engine.rootObjects().first();
            struct TransferHeartbeat {
                QElapsedTimer clock;
                qint64 previous = 0;
                qint64 peak = 0;
                qint64 peakStart = 0;
                void observe() {
                    const auto now = clock.elapsed();
                    if (now - previous > peak) {
                        peak = now - previous;
                        peakStart = previous;
                    }
                    previous = now;
                }
            };
            const auto review = std::make_shared<TransferHeartbeat>();
            const auto adoption = std::make_shared<TransferHeartbeat>();
            if (qEnvironmentVariable("WAVE_DEBUG_ASSISTANT_CASE")
                    .startsWith(QStringLiteral("collaboration-rhythm-transfer"))) {
                // The QML heartbeat also sees render cadence. Use a precise
                // native timer to measure the event loop independently.
                for (const auto& [operation, heartbeat] :
                     {std::pair(QStringLiteral("review"), review),
                      std::pair(QStringLiteral("apply"), adoption)}) {
                    auto* pulse = new QTimer(root);
                    pulse->setTimerType(Qt::PreciseTimer);
                    pulse->setInterval(20);
                    QObject::connect(pulse, &QTimer::timeout, pulse, [heartbeat] {
                        heartbeat->observe();
                    });
                    QObject::connect(
                        &rhythm_cue,
                        &RhythmCueController::transferChanged,
                        pulse,
                        [&rhythm_cue, pulse, operation, heartbeat] {
                            if (rhythm_cue.transferName() == operation) {
                                *heartbeat = {};
                                heartbeat->clock.start();
                                pulse->start();
                            }
                        }
                    );
                    QObject::connect(
                        &rhythm_cue,
                        &RhythmCueController::transferFinished,
                        pulse,
                        [pulse, operation, heartbeat](const QString& finished) {
                            if (operation == finished) {
                                heartbeat->observe();
                                pulse->stop();
                            }
                        }
                    );
                }
            }
            auto* timer = new QTimer(root);
            timer->setInterval(200);
            QObject::connect(timer, &QTimer::timeout, root, [root, reportPath, review, adoption] {
                const QString capture_path =
                    root->property("independentSmokeCapturePath").toString();
                if (!capture_path.isEmpty()) {
                    auto* const window = qobject_cast<QQuickWindow*>(root);
                    root->setProperty(
                        "independentSmokeCaptureSucceeded",
                        window && window->grabWindow().save(capture_path)
                    );
                    root->setProperty("independentSmokeCapturePath", QString());
                }
                const int stage = root->property("independentSmokeStage").toInt();
                if ((stage == 3 || stage == 6)
                    && !QFile::exists(reportPath + QStringLiteral(".%1.png").arg(stage))) {
                    if (auto* window = qobject_cast<QQuickWindow*>(root))
                        window->grabWindow().save(
                            reportPath + QStringLiteral(".%1.png").arg(stage)
                        );
                }
                const QByteArray report =
                    root->property("independentSmokeReport").toString().toUtf8();
                if (report.isEmpty())
                    return;
                QJsonObject object = QJsonDocument::fromJson(report).object();
                object.insert(QStringLiteral("workspace"), QDir::currentPath());
                if (review->clock.isValid()) {
                    object.insert(QStringLiteral("native_review_ms"), review->previous);
                    object.insert(QStringLiteral("native_review_gap_ms"), review->peak);
                    object.insert(QStringLiteral("native_review_gap_start_ms"), review->peakStart);
                    if (const auto* window = qobject_cast<QQuickWindow*>(root))
                        object.insert(
                            QStringLiteral("window_swap_interval"),
                            window->requestedFormat().swapInterval()
                        );
                }
                if (adoption->clock.isValid()) {
                    object.insert(QStringLiteral("native_adopt_ms"), adoption->previous);
                    object.insert(QStringLiteral("native_adopt_gap_ms"), adoption->peak);
                    object.insert(QStringLiteral("native_adopt_gap_start_ms"), adoption->peakStart);
                }
                QFile file(reportPath);
                if (file.open(QIODevice::WriteOnly))
                    file.write(QJsonDocument(object).toJson());
                if (auto* window = qobject_cast<QQuickWindow*>(root))
                    window->grabWindow().save(reportPath + QStringLiteral(".png"));
                QGuiApplication::exit(object.value(QStringLiteral("ok")).toBool() ? 0 : 2);
            });
            timer->start();
        }
        // Headless smoke aids: ECHO_DEBUG_SCREENSHOT=/path.png captures the
        // first window after the shell settles; ECHO_DEBUG_AUTOPLAY=/file.wav
        // plays a recording first (used together for automated playback
        // smoke). Both are dev-only.
        if (const char* autoplay = std::getenv("ECHO_DEBUG_AUTOPLAY")) {
            const QString autoplay_path = QString::fromUtf8(autoplay);
            QTimer::singleShot(500, &player, [&player, autoplay_path] {
                qInfo("autoplay: %s", qPrintable(autoplay_path));
                player.play(autoplay_path);
            });
        }
        if (std::getenv("ECHO_DEBUG_OPEN_SETTINGS") != nullptr) {
            QObject* root = engine.rootObjects().first();
            QTimer::singleShot(250, root, [root] {
                QMetaObject::invokeMethod(root, "openSettings");
            });
        }
        if (const char* shot = std::getenv("ECHO_DEBUG_SCREENSHOT")) {
            if (auto* window = qobject_cast<QQuickWindow*>(engine.rootObjects().first())) {
                const int delay =
                    (std::getenv("ECHO_DEBUG_AUTOPLAY") || std::getenv("ECHO_DEBUG_OPEN_SETTINGS"))
                        ? 3000
                        : 800;
                QTimer::singleShot(delay, window, [window, shot] {
                    window->grabWindow().save(QString::fromUtf8(shot));
                    QGuiApplication::exit(0);
                });
            }
        }
        return QGuiApplication::exec();
    } catch (const rust::Error& error) {
        std::cerr << "cannot open catalog " << catalog << ": " << error.what() << std::endl;
        return 1;
    }
}
