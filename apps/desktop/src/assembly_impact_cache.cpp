#include "assembly_impact_cache.hpp"

#include <QCryptographicHash>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonDocument>
#include <algorithm>
#include <iterator>
#include <utility>

#if defined(Q_OS_MACOS) || defined(Q_OS_LINUX)
#include <sys/stat.h>
#endif

namespace {

constexpr qsizetype retained_measurements = 8;

std::optional<QVariantList> source_version(const QString& path) {
#if defined(Q_OS_MACOS) || defined(Q_OS_LINUX)
    struct stat file{};
    if (::stat(QFile::encodeName(path).constData(), &file) != 0 || !S_ISREG(file.st_mode))
        return std::nullopt;
#ifdef Q_OS_MACOS
    const auto& modified = file.st_mtimespec;
    const auto& changed = file.st_ctimespec;
#else
    const auto& modified = file.st_mtim;
    const auto& changed = file.st_ctim;
#endif
    return QVariantList{
        static_cast<qulonglong>(file.st_dev),
        static_cast<qulonglong>(file.st_ino),
        static_cast<qlonglong>(file.st_size),
        static_cast<qlonglong>(modified.tv_sec),
        static_cast<qlonglong>(modified.tv_nsec),
        static_cast<qlonglong>(changed.tv_sec),
        static_cast<qlonglong>(changed.tv_nsec)
    };
#else
    const QFileInfo file(path);
    const auto changed = file.metadataChangeTime();
    if (!file.isFile() || !changed.isValid())
        return std::nullopt;
    return QVariantList{
        file.canonicalFilePath(),
        file.size(),
        file.lastModified().toMSecsSinceEpoch(),
        changed.toMSecsSinceEpoch()
    };
#endif
}

bool current_sources(const AssemblyImpactCache::Input& input) {
    for (auto source = input.sources.cbegin(); source != input.sources.cend(); ++source) {
        if (source_version(source.key()) != source.value())
            return false;
    }
    return true;
}

std::optional<QVariantMap> candidate_identity(QVariantMap candidate) {
    // Dialogue preview can give split clips and unadmitted takes new IDs on
    // every visit. The mixer resolves the source by clip ID, then uses the
    // attached source and the ordered clip parameters.
    QHash<QString, QVariantMap> sources;
    for (const auto& value : candidate.take(QStringLiteral("clipSources")).toList()) {
        auto source = value.toMap();
        const auto id = source.take(QStringLiteral("clipId")).toString();
        sources.insert(id, std::move(source));
    }
    auto tracks = candidate.value(QStringLiteral("tracks")).toList();
    for (auto& value : tracks) {
        auto track = value.toMap();
        auto clips = track.value(QStringLiteral("clips")).toList();
        for (auto& item : clips) {
            auto clip = item.toMap();
            const auto source = sources.constFind(clip.take(QStringLiteral("id")).toString());
            if (source == sources.cend())
                return std::nullopt;
            clip.remove(QStringLiteral("assetId"));
            clip.insert(QStringLiteral("resolvedSource"), *source);
            item = std::move(clip);
        }
        track.insert(QStringLiteral("clips"), std::move(clips));
        value = std::move(track);
    }
    candidate.insert(QStringLiteral("tracks"), std::move(tracks));
    return candidate;
}

} // namespace

std::optional<AssemblyImpactCache::Input> AssemblyImpactCache::capture(
    const QVariantMap& original,
    const QVariantMap& candidate,
    const QVariantList& editedRanges,
    qint64 auditionEndMillis
) {
    auto normalized = candidate_identity(candidate);
    if (!normalized)
        return std::nullopt;

    Input input;
    for (const auto* mix : {&original, &candidate}) {
        for (const auto& value : mix->value(QStringLiteral("clipSources")).toList()) {
            const auto source = value.toMap();
            const auto audio = source.value(QStringLiteral("path")).toString();
            if (audio.isEmpty())
                return std::nullopt;
            const auto impulse =
                source.value(QStringLiteral("impulseResponsePreparedPath")).toString();
            for (const auto& path : {audio, impulse}) {
                if (path.isEmpty() || input.sources.contains(path))
                    continue;
                auto version = source_version(path);
                if (!version)
                    return std::nullopt;
                input.sources.insert(path, std::move(*version));
            }
        }
    }
    if (input.sources.isEmpty())
        return std::nullopt;
    const auto encoded =
        QJsonDocument::fromVariant(
            QVariantList{original, std::move(*normalized), editedRanges, auditionEndMillis}
        )
            .toJson(QJsonDocument::Compact);
    input.mix = QCryptographicHash::hash(encoded, QCryptographicHash::Sha256);
    return input;
}

QString AssemblyImpactCache::portableFingerprint(
    QVariantMap original,
    QVariantMap candidate,
    const QVariantList& editedRanges,
    qint64 auditionEndFrame,
    const QByteArray& renderer,
    const std::function<QByteArray(const QString&)>& digest
) {
    if (renderer.isEmpty())
        return {};
    QHash<QString, QString> content;
    for (auto* mix : {&original, &candidate}) {
        auto sources = mix->value(QStringLiteral("clipSources")).toList();
        for (auto& item : sources) {
            auto source = item.toMap();
            for (const auto& field :
                 {QStringLiteral("path"), QStringLiteral("impulseResponsePreparedPath")}) {
                const auto path = source.value(field).toString();
                if (path.isEmpty())
                    continue;
                auto found = content.constFind(path);
                if (found == content.cend()) {
                    const auto hash = digest(path);
                    if (hash.isEmpty())
                        return {};
                    found = content.insert(path, QString::fromLatin1(hash.toHex()));
                }
                source.insert(field, *found);
            }
            item = std::move(source);
        }
        mix->insert(QStringLiteral("clipSources"), std::move(sources));
    }
    auto normalized = candidate_identity(std::move(candidate));
    if (!normalized || content.isEmpty())
        return {};
    const auto bytes = QJsonDocument::fromVariant(
                           QVariantList{
                               QStringLiteral("wave-full-mix-impact-v1"),
                               QString::fromLatin1(renderer.toHex()),
                               std::move(original),
                               std::move(*normalized),
                               editedRanges,
                               auditionEndFrame
                           }
    )
                           .toJson(QJsonDocument::Compact);
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex());
}

QVariantMap AssemblyImpactCache::restorePortable(
    const QVariantMap& saved,
    const QString& fingerprint,
    quint64 auditionEndFrame,
    quint64 maximumEndFrame
) {
    if (fingerprint.isEmpty() || saved.value(QStringLiteral("portable_key")) != fingerprint
        || !saved.value(QStringLiteral("project_wide")).toBool()
        || saved.value(QStringLiteral("unavailable")).toBool())
        return {};
    bool valid_start, valid_end, valid_count;
    const auto start = saved.value(QStringLiteral("window_start_frame")).toULongLong(&valid_start);
    const auto end = saved.value(QStringLiteral("window_end_frame")).toULongLong(&valid_end);
    const auto count = saved.value(QStringLiteral("outside_frames")).toULongLong(&valid_count);
    const auto spans = saved.value(QStringLiteral("outside"));
    if (!valid_start || !valid_end || !valid_count || start != 0 || end == 0
        || end > maximumEndFrame || count > end || spans.typeId() != QMetaType::QVariantList)
        return {};

    quint64 previous = 0, changed = 0;
    std::optional<std::pair<quint64, quint64>> first_tail;
    for (const auto& item : spans.toList()) {
        const auto span = item.toMap();
        bool valid_first, valid_last;
        const auto first = span.value(QStringLiteral("start_frame")).toULongLong(&valid_first);
        const auto last = span.value(QStringLiteral("end_frame")).toULongLong(&valid_last);
        if (!valid_first || !valid_last || first < previous || first >= last || last > end)
            return {};
        previous = last;
        changed += last - first;
        if (!first_tail && last > auditionEndFrame)
            first_tail = {std::max(first, auditionEndFrame), last};
    }
    const auto cue = saved.value(QStringLiteral("tail_cue_frame"));
    bool valid_cue;
    const auto cue_frame = cue.toULongLong(&valid_cue);
    if (changed > count || valid_cue != first_tail.has_value()
        || (first_tail && (cue_frame < first_tail->first || cue_frame >= first_tail->second)))
        return {};

    QVariantMap result{
        {QStringLiteral("portable_key"), fingerprint},
        {QStringLiteral("project_wide"), true},
        {QStringLiteral("restored"), true},
        {QStringLiteral("window_start_frame"), start},
        {QStringLiteral("window_end_frame"), end},
        {QStringLiteral("outside_frames"), count},
        {QStringLiteral("outside"), spans}
    };
    if (first_tail)
        result.insert(QStringLiteral("tail_cue_frame"), cue_frame);
    return result;
}

QVariantMap AssemblyImpactCache::find(const Input& input) {
    const auto entry =
        std::ranges::find_if(entries_, [&](const auto& item) { return item.input == input; });
    if (entry == entries_.end())
        return {};
    const auto index = std::distance(entries_.begin(), entry);
    const auto result = entry->impact;
    entries_.move(index, entries_.size() - 1);
    return result;
}

bool AssemblyImpactCache::remember(Input input, QVariantMap& impact) {
    if (!current_sources(input))
        return false;
    if (!impact.value(QStringLiteral("project_wide")).toBool()
        || impact.value(QStringLiteral("unavailable")).toBool())
        return true;
    const auto receipt = QString::number(++next_receipt_);
    impact.insert(QStringLiteral("measurement_id"), receipt);
    if (entries_.size() == retained_measurements)
        entries_.removeFirst();
    entries_.append({std::move(input), receipt, impact});
    return true;
}

bool AssemblyImpactCache::current(const QString& receipt) const {
    const auto entry =
        std::ranges::find_if(entries_, [&](const auto& item) { return item.receipt == receipt; });
    return entry != entries_.cend() && current_sources(entry->input);
}

void AssemblyImpactCache::clear() {
    entries_.clear();
}
