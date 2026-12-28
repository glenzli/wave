#pragma once

#include <QByteArray>
#include <QList>
#include <QMap>
#include <QVariant>
#include <optional>

// Completed full-mix measurements owned by one open review. No audio is retained.
class AssemblyImpactCache {
  public:
    struct Input {
        QByteArray mix;
        QMap<QString, QVariantList> sources;
        bool operator==(const Input&) const = default;
    };

    static std::optional<Input> capture(
        const QVariantMap& original,
        const QVariantMap& candidate,
        const QVariantList& editedRanges,
        qint64 auditionEndMillis
    );
    [[nodiscard]] QVariantMap find(const Input& input);
    [[nodiscard]] bool remember(Input input, QVariantMap& impact);
    [[nodiscard]] bool current(const QString& receipt) const;
    [[nodiscard]] bool empty() const {
        return entries_.isEmpty();
    }
    void clear();

  private:
    struct Entry {
        Input input;
        QString receipt;
        QVariantMap impact;
    };
    QList<Entry> entries_;
    quint64 next_receipt_ = 0;
};
