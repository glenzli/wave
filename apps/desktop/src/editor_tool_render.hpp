#pragma once
#include <QJsonObject>
class DesktopBackend;
QJsonObject renderEditorToolJob(DesktopBackend& backend, const QJsonObject& job);
