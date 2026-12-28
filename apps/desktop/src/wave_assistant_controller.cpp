#include "wave_assistant_controller.hpp"
#include "rust/cxx.h"
#include <QCryptographicHash>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QSettings>
#include <QStandardPaths>
#include <QtConcurrent>

namespace {
QString fromRust(const rust::String& value) {
    return QString::fromUtf8(value.data(), static_cast<qsizetype>(value.size()));
}
QSettings settingsFile() {
    const auto path = QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation);
    QDir().mkpath(path);
    return QSettings(path + QStringLiteral("/wave.conf"), QSettings::IniFormat);
}
bool knownProvider(const QString& value) {
    return value == QStringLiteral("codex") || value == QStringLiteral("agy");
}
QVariantMap defaultProvider() {
    return {{"executable", QString()}, {"model", QString()}, {"effort", QString()}};
}
} // namespace
WaveAssistantController::WaveAssistantController(const QString& catalog, QObject* parent) :
    QObject(parent) {
    auto config = settingsFile();
    settings_ = config.value(QStringLiteral("assistant/preferences")).toMap();
    if (!knownProvider(settings_.value("provider").toString()))
        settings_.insert("provider", QStringLiteral("codex"));
    for (const auto& provider : {QStringLiteral("codex"), QStringLiteral("agy")}) {
        if (settings_.value(provider).toMap().isEmpty())
            settings_.insert(provider, defaultProvider());
    }
    try {
        assistant_ = std::make_unique<rust::Box<echo::desktop::WaveAssistant>>(
            echo::desktop::wave_assistant_open(QFileInfo(catalog).absoluteFilePath().toStdString())
        );
        readHistory(fromRust((*assistant_)->wave_assistant_history()));
    } catch (const rust::Error& error) {
        error_ = QString::fromUtf8(error.what());
    }
    connect(&watcher_, &QFutureWatcher<Result>::finished, this, [this] {
        const auto result = watcher_.result();
        if (result.kind == QStringLiteral("models")) {
            loading_model_provider_.clear();
            if (result.error.isEmpty()) {
                models_.insert(
                    result.provider,
                    QJsonDocument::fromJson(result.json.toUtf8()).toVariant()
                );
                model_errors_.remove(result.provider);
            } else {
                model_errors_.insert(result.provider, result.error);
            }
            emit modelsChanged();
        } else {
            error_ = result.error;
            if (error_.isEmpty()) {
                readHistory(result.json);
                emit projectChanged();
            }
        }
        busy_ = false;
        emit stateChanged();
    });
}
WaveAssistantController::~WaveAssistantController() {
    cancel();
    watcher_.waitForFinished();
}
void WaveAssistantController::readHistory(const QString& value) {
    exchanges_ =
        QJsonDocument::fromJson(value.toUtf8()).toVariant().toMap().value("exchanges").toList();
    for (auto& row : exchanges_) {
        auto item = row.toMap();
        if (item.value("status").toString() == "running") {
            item.insert("status", "failed");
            item.insert("error", "conversation_interrupted");
            row = item;
        }
    }
    emit historyChanged();
}
void WaveAssistantController::saveSettings() {
    auto settings = settingsFile();
    settings.setValue(QStringLiteral("assistant/preferences"), settings_);
    emit settingsChanged();
}
void WaveAssistantController::configure(const QString& provider, const QString& executable) {
    if (busy() || !knownProvider(provider))
        return;
    auto option = settings_.value(provider).toMap();
    option.insert("executable", executable.trimmed());
    option.insert("model", QString());
    option.insert("effort", QString());
    settings_.insert(provider, option);
    models_.remove(provider);
    model_errors_.remove(provider);
    saveSettings();
    emit modelsChanged();
    emit stateChanged();
}
void WaveAssistantController::selectModel(
    const QString& provider,
    const QString& model,
    const QString& effort
) {
    if (busy() || !knownProvider(provider))
        return;
    auto option = settings_.value(provider).toMap();
    option.insert("model", model);
    option.insert("effort", effort);
    settings_.insert(provider, option);
    settings_.insert("provider", provider);
    saveSettings();
}
void WaveAssistantController::loadModels(const QString& provider) {
    if (knownProvider(provider))
        begin("models", provider, settings_.value(provider).toMap().value("executable").toString());
}
void WaveAssistantController::send(const QString& message, const QVariantMap& context) {
    if (message.trimmed().isEmpty() || busy())
        return;
    const auto provider = settings_.value("provider").toString();
    const auto selection = settings_.value(provider).toMap();
    const auto request = QVariantMap{
        {"provider", provider},
        {"executable", selection.value("executable")},
        {"model", selection.value("model")},
        {"effort", selection.value("effort")},
        {"message", message},
        {"context", context}
    };
    begin(
        "send",
        provider,
        QString::fromUtf8(QJsonDocument::fromVariant(request).toJson(QJsonDocument::Compact))
    );
}
void WaveAssistantController::cancel() {
    if (assistant_ && busy())
        (*assistant_)->wave_assistant_cancel();
}
bool WaveAssistantController::validate(const QString& id, const QVariantMap& context) {
    if (busy() || !assistant_)
        return false;
    try {
        (*assistant_)
            ->wave_assistant_validate(
                id.toStdString(),
                QJsonDocument::fromVariant(context).toJson(QJsonDocument::Compact).toStdString()
            );
        return true;
    } catch (const rust::Error&) {
        return false;
    }
}
bool WaveAssistantController::resolve(
    const QString& id,
    const QString& status,
    const QVariantList& clipIds,
    const QVariantList& dialogueRanges,
    const QVariantList& roughCutRanges
) {
    if (busy() || !assistant_)
        return false;
    try {
        readHistory(fromRust((*assistant_)
                                 ->wave_assistant_resolve(
                                     id.toStdString(),
                                     status.toStdString(),
                                     QJsonDocument::fromVariant(clipIds)
                                         .toJson(QJsonDocument::Compact)
                                         .toStdString(),
                                     QJsonDocument::fromVariant(dialogueRanges)
                                         .toJson(QJsonDocument::Compact)
                                         .toStdString(),
                                     QJsonDocument::fromVariant(roughCutRanges)
                                         .toJson(QJsonDocument::Compact)
                                         .toStdString()
                                 )));
        emit projectChanged();
        return true;
    } catch (const rust::Error& error) {
        error_ = QString::fromUtf8(error.what());
        emit stateChanged();
        return false;
    }
}
void WaveAssistantController::newConversation() {
    begin("new", {});
}
QString WaveAssistantController::fingerprint(const QString& context) const {
    return QString::fromLatin1(
        QCryptographicHash::hash(context.toUtf8(), QCryptographicHash::Sha256).toHex()
    );
}
void WaveAssistantController::begin(
    const QString& kind,
    const QString& provider,
    const QString& value
) {
    if (busy() || !assistant_)
        return;
    if (kind == QStringLiteral("models"))
        loading_model_provider_ = provider;
    else
        error_.clear();
    const auto* owner = &**assistant_;
    busy_ = true;
    watcher_.setFuture(QtConcurrent::run([owner, kind, provider, value] {
        Result result{kind, provider, {}, {}};
        try {
            if (kind == QStringLiteral("models"))
                result.json = fromRust(
                    owner->wave_assistant_models(provider.toStdString(), value.toStdString())
                );
            else if (kind == QStringLiteral("send"))
                result.json = fromRust(owner->wave_assistant_send(value.toStdString()));
            else
                result.json = fromRust(owner->wave_assistant_new());
        } catch (const rust::Error& error) {
            result.error = QString::fromUtf8(error.what());
        }
        return result;
    }));
    emit stateChanged();
}
