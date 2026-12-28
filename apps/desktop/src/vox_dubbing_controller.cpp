#include "vox_dubbing_controller.hpp"
#include "echo-desktop-bridge/src/lib.rs.h"
#include "editor_recovery.hpp"
#include "rust/cxx.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>

namespace {
QString fromRust(const rust::String& value) {
    return QString::fromUtf8(value.data(), static_cast<qsizetype>(value.size()));
}
std::string encode(const QVariantMap& value) {
    return QJsonDocument::fromVariant(value).toJson(QJsonDocument::Compact).toStdString();
}
QVariantMap object(const rust::String& value) {
    return QJsonDocument::fromJson(fromRust(value).toUtf8()).object().toVariantMap();
}
QStringList voxCandidates() {
    auto override = qEnvironmentVariable("WAVE_VOX_BINARY");
    if (override.isEmpty())
        override = qEnvironmentVariable("ECHO_VOX_BINARY");
    if (!override.isEmpty())
        return {override};
    const auto home = QDir::homePath();
    return {
        home + "/lab/.vox-local-build/current-web-debug/Vox.app/Contents/MacOS/Vox",
        home + "/lab/.vox-local-build/current-debug/Vox.app/Contents/MacOS/Vox",
        home + "/Applications/Vox.app/Contents/MacOS/Vox",
        QStringLiteral("/Applications/Vox.app/Contents/MacOS/Vox")
    };
}
bool compatible(const QString& program) {
    const QFileInfo executable(program);
    if (!executable.isAbsolute() || !executable.isFile() || !executable.isExecutable())
        return false;
    QProcess probe;
    probe.setProgram(program);
    probe.setArguments({QStringLiteral("--dubbing-capabilities")});
    probe.start();
    if (!probe.waitForStarted(1000) || !probe.waitForFinished(2500)) {
        probe.kill();
        probe.waitForFinished(1000);
        return false;
    }
    const auto response = QJsonDocument::fromJson(probe.readAllStandardOutput()).object();
    return probe.exitStatus() == QProcess::NormalExit && probe.exitCode() == 0
           && response.value("ok").toBool() && response.value("schema_version").toInt() == 1
           && response.value("request_schema").toString() == "echo.vox-dubbing-request/1"
           && response.value("result_schema").toString() == "vox.echo-dubbing-result/1";
}
} // namespace

VoxDubbingController::VoxDubbingController(
    const echo::desktop::LibrarySession& session,
    QObject* parent
) :
    QObject(parent), session_(session),
    taskHome_(
        QFileInfo(EditorRecovery::sessionHome() + QStringLiteral("-VoxDubbing")).absoluteFilePath()
    ),
    preview_(QDir::temp().filePath(QStringLiteral("wave-vox-review-XXXXXX"))) {}

QVariantMap VoxDubbingController::error(const QString& detail) {
    // Contract details can be useful for malformed files from another program.
    return {{QStringLiteral("error"), tr("Vox dubbing: %1").arg(detail)}};
}

QVariantMap VoxDubbingController::create(const QVariantMap& spec) {
    try {
        return object(
            echo::desktop::vox_dubbing_create(session_, taskHome_.toStdString(), encode(spec))
        );
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QVariantMap VoxDubbingController::tasks(const QString& project) const {
    if (project.isEmpty())
        return {{QStringLiteral("tasks"), QVariantList{}}};
    try {
        const auto values = echo::desktop::vox_dubbing_list(
            session_,
            taskHome_.toStdString(),
            project.toStdString()
        );
        return {
            {QStringLiteral("tasks"),
             QJsonDocument::fromJson(fromRust(values).toUtf8()).toVariant().toList()}
        };
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QVariantMap VoxDubbingController::launch(const QString& requestId) const {
    try {
        const auto path = fromRust(
            echo::desktop::vox_dubbing_request_path(
                session_,
                taskHome_.toStdString(),
                requestId.toStdString()
            )
        );
        for (const auto& executable : voxCandidates()) {
            if (compatible(executable)) {
                qint64 pid = 0;
                if (QProcess::startDetached(
                        executable,
                        {QStringLiteral("--dubbing-request"), path},
                        QFileInfo(executable).absolutePath(),
                        &pid
                    ))
                    return {{QStringLiteral("ok"), true}, {QStringLiteral("pid"), pid}};
                return error(tr("Vox could not be opened."));
            }
        }
        return error(tr("A compatible Vox application was not found. Install or configure Vox."));
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QVariantMap VoxDubbingController::reference(const QString& requestId, bool publish) const {
    try {
        const auto path = echo::desktop::vox_dubbing_reference(
            session_,
            taskHome_.toStdString(),
            requestId.toStdString(),
            publish
        );
        return {
            {QStringLiteral("url"),
             QUrl::fromLocalFile(QString::fromUtf8(path.data(), path.size()))}
        };
    } catch (const rust::Error& failure) {
        return error(QString::fromUtf8(failure.what()));
    }
}

QVariantMap VoxDubbingController::cancel(const QString& requestId) const {
    try {
        echo::desktop::vox_dubbing_cancel(
            session_,
            taskHome_.toStdString(),
            requestId.toStdString()
        );
        return {{QStringLiteral("ok"), true}};
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QVariantMap VoxDubbingController::review(const QVariantMap& selection) {
    if (!preview_.isValid())
        return error(tr("The voice preview directory could not be created."));
    try {
        auto result = object(
            echo::desktop::vox_dubbing_review(
                session_,
                taskHome_.toStdString(),
                preview_.path().toStdString(),
                encode(selection)
            )
        );
        result.insert(
            QStringLiteral("audioUrl"),
            QUrl::fromLocalFile(result.value(QStringLiteral("preview_path")).toString())
        );
        return result;
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QVariantMap VoxDubbingController::apply(const QVariantMap& spec) const {
    try {
        return object(
            echo::desktop::vox_dubbing_apply(session_, taskHome_.toStdString(), encode(spec))
        );
    } catch (const rust::Error& e) {
        return error(QString::fromUtf8(e.what()));
    }
}
QString VoxDubbingController::localPath(const QUrl& url) const {
    return url.isLocalFile() ? QFileInfo(url.toLocalFile()).absoluteFilePath() : QString{};
}
