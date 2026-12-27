//! Asynchronous, bounded source waveform projection for the arrangement editor.
#pragma once

#include <QObject>
#include <QQmlPropertyMap>
#include <QSet>
#include <QThreadPool>
#include <QVariantMap>

class AssemblyWaveformController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap waveforms READ waveforms NOTIFY waveformsChanged)
    Q_PROPERTY(QQmlPropertyMap* sourceWaveforms READ sourceWaveforms CONSTANT)

  public:
    AssemblyWaveformController(QString catalogPath, QString cacheRoot, QObject* parent = nullptr);
    ~AssemblyWaveformController() override;
    Q_INVOKABLE void setSources(const QStringList& assetIds);
    [[nodiscard]] QVariantMap waveforms() const;
    [[nodiscard]] QQmlPropertyMap* sourceWaveforms() {
        return &source_waveforms_;
    }

  signals:
    void waveformsChanged();

  private:
    void requestNext();
    QString catalog_path_;
    QString cache_root_;
    QThreadPool pool_;
    QSet<QString> wanted_;
    QQmlPropertyMap source_waveforms_;
    bool loading_ = false;
};
