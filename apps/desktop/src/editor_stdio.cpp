//! Ordered, bounded JSON-lines service in an exclusively owned private session.
//! Runs before GUI/preferences/background workers; never attaches the Library.
#include "editor_stdio.hpp"
#include "desktop_backend.hpp"
#include "echo-desktop-bridge/src/lib.rs.h"
#include "editor_listening_render.hpp"
#include "editor_recovery.hpp"
#include "editor_tool_render.hpp"
#include "rust/cxx.h"
#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QUuid>
#include <iostream>
#include <stdexcept>

namespace {
void emitResponse(const QJsonObject& value) {
    std::cout << QJsonDocument(value).toJson(QJsonDocument::Compact).constData() << std::endl;
}
QJsonObject errorResponse(const char* code, const QString& message) {
    return {
        {"schema_version", 1},
        {"ok", false},
        {"error", QJsonObject{{"code", code}, {"message", message}}}
    };
}
// Discard an overlong line without accumulating it. Preserve raw JSON fields
// for serde's duplicate/unknown-field rejection across the CXX UTF-8 boundary.
bool readRequest(QByteArray& line, bool& tooLong) {
    line.clear();
    tooLong = false;
    char ch;
    bool received = false;
    while (std::cin.get(ch)) {
        received = true;
        if (ch == '\n')
            return true;
        if (line.size() < 65536)
            line.append(ch);
        else
            tooLong = true;
    }
    return received;
}
} // namespace
int runEditorStdio(int argc, char* argv[]) {
    QCoreApplication application(argc, argv);
    QCoreApplication::setApplicationName(QStringLiteral("Wave"));
    QCoreApplication::setOrganizationName(QStringLiteral("Wave"));
    try {
        const auto args = application.arguments();
        if (args.size() == 3 && args[1] == "--editor-stdio" && args[2] == "--capabilities") {
            const auto contract = echo::desktop::editor_tool_capabilities();
            auto value = QJsonDocument::fromJson(
                             QByteArray(contract.data(), static_cast<qsizetype>(contract.size()))
            )
                             .object();
            value.insert("listening_render_schema", 1);
            emitResponse(value);
            return 0;
        }
        if (args.size() == 5 && args[1] == "--editor-stdio" && args[2] == "--render-listening") {
            emitResponse(WaveListeningRender::run(args[3], args[4]));
            return 0;
        }
        const bool projectInput =
            args.size() == 6 && args[2] == "--project" && args[4] == "--project-hash";
        if (args.size() < 4 || args[1] != "--editor-stdio"
            || (!projectInput
                && (args.size() != 4 || (args[2] != "--input" && args[2] != "--resume-tool"))))
            throw std::runtime_error(
                "usage: Echo --editor-stdio (--capabilities | --input AUDIO | --resume-tool "
                "SESSION | --project "
                "PROJECT --project-hash BLAKE3)"
            );
        const bool fresh = args[2] != "--resume-tool";
        const auto explicitPath = QFileInfo(args[3]).canonicalFilePath();
        if (explicitPath.isEmpty())
            throw std::runtime_error("explicit input or session does not exist");
        // A sibling, not a child: GUI recovery owns and may delete its roots
        // on clean close. Tool receipts must survive normal process exit.
        const auto sessionHome = EditorRecovery::sessionHome() + QStringLiteral("-Tools");
        if (!QDir().mkpath(sessionHome))
            throw std::runtime_error("cannot create private session home");
        const auto canonicalHome = QFileInfo(sessionHome).canonicalFilePath();
        const auto id = fresh ? QUuid::createUuid().toString(QUuid::WithoutBraces) : QString{};
        const auto root = fresh ? QDir(canonicalHome).filePath(id) : explicitPath;
        if (fresh) {
            if (!QFileInfo(explicitPath).isFile() || !QDir(canonicalHome).mkdir(id))
                throw std::runtime_error("cannot create exclusive tool session");
        } else if (QFileInfo(root).canonicalPath() != canonicalHome) {
            throw std::runtime_error("resume requires a direct child of the private session home");
        }
        QLockFile lock(QDir(root).filePath(QStringLiteral("session.lock")));
        if (!lock.tryLock(0))
            throw std::runtime_error("session is already owned by another process");
        if (!QDir::setCurrent(root))
            throw std::runtime_error("cannot enter private tool session");
        DesktopBackend backend(
            projectInput ? echo::desktop::open_editor_tool_project(
                               root.toStdString(),
                               explicitPath.toStdString(),
                               args[5].toStdString(),
                               id.toStdString()
                           )
            : fresh      ? echo::desktop::create_editor_tool_session(
                               root.toStdString(),
                               explicitPath.toStdString(),
                               id.toStdString()
                           )
                    : echo::desktop::open_editor_tool_session(root.toStdString(), id.toStdString())
        );
        const auto snapshot =
            QJsonDocument::fromJson(backend.editorToolRequest(R"({"command":"snapshot"})"))
                .object();
        if (!snapshot.value("ok").toBool()) {
            emitResponse(snapshot);
            return 2;
        }
        emitResponse(
            {{"schema_version", 1}, {"ok", true}, {"command", "ready"}, {"snapshot", snapshot}}
        );
        QByteArray request;
        bool tooLong = false;
        while (readRequest(request, tooLong)) {
            if (tooLong) {
                emitResponse(errorResponse(
                    "request_too_large",
                    QStringLiteral("maximum request size is 65536 bytes")
                ));
                continue;
            }
            if (QString::fromUtf8(request).toUtf8() != request) {
                emitResponse(errorResponse("invalid_utf8", QStringLiteral("JSON must be UTF-8")));
                continue;
            }
            auto response = QJsonDocument::fromJson(backend.editorToolRequest(request)).object();
            if (response.contains("internal_render_job"))
                response =
                    renderEditorToolJob(backend, response.value("internal_render_job").toObject());
            emitResponse(response);
            if (response.value("ok").toBool() && response.value("command").toString() == "quit")
                break;
        }
        return 0;
    } catch (const std::exception& error) {
        const auto message = QString::fromUtf8(error.what());
        emitResponse(errorResponse(
            message.contains(QStringLiteral("[session_locked]")) ? "session_locked"
            : message.contains(QStringLiteral("[session_recovery_required]"))
                ? "session_recovery_required"
            : message.contains(QStringLiteral("[project_hash_conflict]")) ? "project_hash_conflict"
            : message.contains(QStringLiteral("[project_recovery_required]"))
                ? "project_recovery_required"
            : message.contains(QStringLiteral("[unsupported_project_scope]"))
                ? "unsupported_project_scope"
                : "startup_failed",
            message
        ));
        return 2;
    }
}
