//! Thin native-host adapter. Typed validation and persistence stay in Rust.
#include "desktop_backend.hpp"
#include "echo-desktop-bridge/src/lib.rs.h"
#include "rust/cxx.h"
QByteArray DesktopBackend::editorToolRequest(const QByteArray& request) const {
    const auto result = echo::desktop::editor_tool_request(
        *session_,
        rust::Str(request.constData(), request.size())
    );
    return QByteArray(result.data(), static_cast<qsizetype>(result.size()));
}
QByteArray DesktopBackend::editorToolFinish(
    const QByteArray& job,
    const QString& candidate,
    const QByteArray& evidence,
    quint32 remainingMs
) const {
    const auto path = candidate.toUtf8();
    const auto result = echo::desktop::editor_tool_finish(
        *session_,
        rust::Str(job.constData(), job.size()),
        rust::Str(path.constData(), path.size()),
        rust::Str(evidence.constData(), evidence.size()),
        remainingMs
    );
    return QByteArray(result.data(), static_cast<qsizetype>(result.size()));
}
