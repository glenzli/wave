//! Renders a saved portable project through Wave's normal mixdown engine.
#pragma once

#include "desktop_backend.hpp"
#include "playback_controller.hpp"
#include "sound_assembly_controller.hpp"

#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QJsonObject>
#include <QTemporaryDir>
#include <algorithm>
#include <stdexcept>

namespace WaveListeningRender {
inline QJsonObject run(const QString& project, const QString& output) {
    const QFileInfo input(project), destination(output);
    if (!input.isAbsolute() || !input.isFile() || !destination.isAbsolute() || destination.exists()
        || destination.isSymLink()
        || destination.suffix().compare(QStringLiteral("wav"), Qt::CaseInsensitive) != 0) {
        throw std::runtime_error("expected a saved project and a new absolute WAV destination");
    }
    QTemporaryDir work,
        delivery(destination.absolutePath() + QStringLiteral("/.wave-listen-XXXXXX"));
    if (!work.isValid() || !delivery.isValid())
        throw std::runtime_error("cannot create temporary listening workspace");
    const auto root = work.filePath(QStringLiteral("project"));
    echo::desktop::editor_open_project(input.canonicalFilePath().toStdString(), root.toStdString());
    if (!QDir::setCurrent(root))
        throw std::runtime_error("cannot enter temporary Wave project");
    struct WorkingDirectory {
        QString original;
        ~WorkingDirectory() {
            QDir::setCurrent(original);
        }
    } restore{work.path()};

    DesktopBackend backend(echo::desktop::open_editor_session("."));
    const auto saved = backend.listSoundAssemblies();
    QVariantMap revision;
    if (saved.isEmpty()) {
        const auto sources = backend.listAssets();
        if (sources.size() != 1)
            throw std::runtime_error("save an arrangement for a project with multiple sources");
        revision = backend.createSoundAssembly(
            QStringLiteral("Listening mix"),
            {sources.first().toMap().value(QStringLiteral("id"))},
            QStringLiteral("sequence")
        );
    } else {
        const auto latest = std::ranges::max_element(saved, {}, [](const QVariant& item) {
            return item.toMap().value(QStringLiteral("revisionId")).toLongLong();
        });
        revision =
            backend.soundAssembly(latest->toMap().value(QStringLiteral("assemblyId")).toString());
    }
    if (revision.contains(QStringLiteral("error")))
        throw std::runtime_error(revision.value(QStringLiteral("error")).toString().toStdString());

    PlaybackController transport;
    SoundAssemblyController renderer(backend, transport);
    renderer.setProperty("exportOptions", QVariantMap{{"format", "wav_pcm24"}});
    QEventLoop loop;
    QObject::connect(&renderer, &SoundAssemblyController::stateChanged, &loop, [&] {
        if (!renderer.running())
            loop.quit();
    });
    const QString candidate = delivery.filePath(QStringLiteral("listening.wav"));
    renderer.exportAssembly(revision, QUrl::fromLocalFile(candidate));
    if (renderer.running())
        loop.exec();
    if (!renderer.hasResult())
        throw std::runtime_error(renderer.errorText().toStdString());
    if (!QFile::rename(candidate, output))
        throw std::runtime_error(
            "cannot publish the listening audio without "
            "replacing an existing file"
        );
    return {{"schema_version", 1}, {"ok", true}, {"command", "render_listening"}};
}
} // namespace WaveListeningRender
