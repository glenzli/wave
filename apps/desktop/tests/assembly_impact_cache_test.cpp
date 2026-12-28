#include "assembly_impact_cache.hpp"

#include <QCryptographicHash>
#include <QFile>
#include <QSaveFile>
#include <QTemporaryDir>
#include <cassert>

namespace {

void write_source(const QString& path, const QByteArray& bytes) {
    QSaveFile file(path);
    assert(file.open(QIODevice::WriteOnly));
    assert(file.write(bytes) == bytes.size());
    assert(file.commit());
}

QVariantMap
mix(const QString& clipId,
    const QString& assetId,
    const QString& path,
    const QString& impulse,
    int revision = 5,
    int busGain = 0,
    int sourceRevision = 0) {
    const QVariantMap clip{
        {"id", clipId},
        {"assetId", assetId},
        {"sourceStartMillis", 100},
        {"sourceEndMillis", 200}
    };
    return {
        {"id", "project"},
        {"revisionId", revision},
        {"tracks", QVariantList{QVariantMap{{"clips", QVariantList{clip}}}}},
        {"buses", QVariantList{QVariantMap{{"gainCentibels", busGain}}}},
        {"clipSources",
         QVariantList{QVariantMap{
             {"clipId", clipId},
             {"path", path},
             {"impulseResponsePreparedPath", impulse},
             {"adjustmentRevisionId", sourceRevision}
         }}}
    };
}

} // namespace

int main() {
    QTemporaryDir directory;
    assert(directory.isValid());
    const QString original_path = directory.filePath("original");
    const QString candidate_path = directory.filePath("take");
    const QString impulse = directory.filePath("response");
    write_source(original_path, "ABCD");
    write_source(candidate_path, "EFGH");
    write_source(impulse, "IJKL");
    const auto original = mix("clip", "asset", original_path, impulse);
    const auto candidate = mix("clip-preview-1", "pending-1", candidate_path, impulse);
    const auto rebuilt_candidate = mix("clip-preview-2", "pending-2", candidate_path, impulse);
    const QVariantList edits{QVariantMap{{"start_ms", 100}, {"end_ms", 200}}};
    const QVariantList another_range{QVariantMap{{"start_ms", 100}, {"end_ms", 201}}};
    const auto input = AssemblyImpactCache::capture(original, candidate, edits, 700);
    assert(input);

    const auto portable = [&](const QVariantMap& base,
                              const QVariantMap& take,
                              const QVariantList& ranges,
                              qint64 end = 700,
                              const QByteArray& renderer = "renderer") {
        return AssemblyImpactCache::portableFingerprint(
            base,
            take,
            ranges,
            end * 48,
            renderer,
            [](const QString& source) {
                QFile file(source);
                assert(file.open(QIODevice::ReadOnly));
                return QCryptographicHash::hash(file.readAll(), QCryptographicHash::Sha256);
            }
        );
    };
    const auto fingerprint = portable(original, candidate, edits);
    assert(!fingerprint.isEmpty());
    const auto reopened_original = directory.filePath("reopened-original");
    const auto reopened_candidate = directory.filePath("reopened-candidate");
    const auto reopened_impulse = directory.filePath("reopened-response");
    write_source(reopened_original, "ABCD");
    write_source(reopened_candidate, "EFGH");
    write_source(reopened_impulse, "IJKL");
    const auto reopened = mix("clip", "asset", reopened_original, reopened_impulse);
    const auto rebuilt = mix("split", "unadmitted", reopened_candidate, reopened_impulse);
    assert(portable(reopened, rebuilt, edits) == fingerprint);
    assert(portable(reopened, rebuilt, another_range) != fingerprint);
    assert(portable(reopened, rebuilt, edits, 701) != fingerprint);
    assert(portable(reopened, rebuilt, edits, 700, "another-renderer") != fingerprint);
    assert(
        portable(mix("clip", "asset", reopened_original, reopened_impulse, 6), rebuilt, edits)
        != fingerprint
    );
    assert(
        portable(mix("clip", "asset", reopened_original, reopened_impulse, 5, -1), rebuilt, edits)
        != fingerprint
    );
    assert(
        portable(mix("clip", "asset", reopened_original, reopened_impulse, 5, 0, 3), rebuilt, edits)
        != fingerprint
    );
    write_source(reopened_candidate, "MNOP");
    assert(portable(reopened, rebuilt, edits) != fingerprint);
    write_source(reopened_candidate, "EFGH");
    write_source(reopened_original, "ABCE");
    assert(portable(reopened, rebuilt, edits) != fingerprint);
    write_source(reopened_original, "ABCD");
    write_source(reopened_impulse, "IJKM");
    assert(portable(reopened, rebuilt, edits) != fingerprint);

    QVariantMap saved{
        {"portable_key", fingerprint},
        {"project_wide", true},
        {"window_start_frame", 0},
        {"window_end_frame", 48000},
        {"outside_frames", 43200},
        {"outside", QVariantList{QVariantMap{{"start_frame", 32000}, {"end_frame", 37000}}}},
        {"tail_cue_frame", 33700},
        {"measurement_id", "previous-process"}
    };
    const auto restored = AssemblyImpactCache::restorePortable(saved, fingerprint, 33600, 48000);
    assert(restored.value("restored").toBool());
    assert(restored.value("tail_cue_frame").toULongLong() == 33700);
    assert(!restored.contains("measurement_id"));
    assert(AssemblyImpactCache::restorePortable(saved, "different", 33600, 48000).isEmpty());
    assert(AssemblyImpactCache::restorePortable(saved, fingerprint, 33600, 47999).isEmpty());
    saved.insert("tail_cue_frame", 37000);
    assert(AssemblyImpactCache::restorePortable(saved, fingerprint, 33600, 48000).isEmpty());

    AssemblyImpactCache cache;
    assert(cache.find(*input).isEmpty());
    QVariantMap failed{{"unavailable", true}};
    assert(cache.remember(*input, failed));
    assert(cache.find(*input).isEmpty());
    QVariantMap result{{"project_wide", true}, {"tail_cue_frame", 5311}};
    assert(cache.remember(*input, result));
    const auto receipt = result.value("measurement_id").toString();
    assert(!receipt.isEmpty() && cache.current(receipt));

    const auto lookup = [&](const QVariantMap& base,
                            const QVariantMap& take,
                            const QVariantList& ranges,
                            qint64 end) {
        const auto key = AssemblyImpactCache::capture(base, take, ranges, end);
        assert(key);
        return cache.find(*key);
    };
    assert(lookup(original, rebuilt_candidate, edits, 700) == result);
    assert(lookup(original, rebuilt_candidate, another_range, 700).isEmpty());
    assert(lookup(original, rebuilt_candidate, edits, 701).isEmpty());
    assert(
        lookup(mix("clip", "asset", original_path, impulse, 6), candidate, edits, 700).isEmpty()
    );
    assert(lookup(
               original,
               mix("clip-preview-1", "pending-1", candidate_path, impulse, 5, -30),
               edits,
               700
    )
               .isEmpty());
    assert(lookup(
               original,
               mix("clip-preview-1", "pending-1", candidate_path, impulse, 5, 0, 3),
               edits,
               700
    )
               .isEmpty());

    // An on-disk replacement at the same path and length cannot restore a result.
    write_source(candidate_path, "MNOP");
    assert(!cache.current(receipt));
    assert(!cache.remember(*input, result));
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());
    const auto with_new_take = AssemblyImpactCache::capture(original, candidate, edits, 700);
    assert(with_new_take && cache.remember(*with_new_take, result));
    const auto current_receipt = result.value("measurement_id").toString();
    write_source(impulse, "QRST");
    assert(!cache.current(current_receipt));
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());

    for (qint64 end = 700; end < 710; ++end) {
        const auto next = AssemblyImpactCache::capture(original, candidate, edits, end);
        assert(next && cache.remember(*next, result));
    }
    assert(lookup(original, rebuilt_candidate, edits, 700).isEmpty());
    assert(lookup(original, rebuilt_candidate, edits, 709) == result);
    cache.clear();
    assert(!cache.current(result.value("measurement_id").toString()));
    assert(lookup(original, rebuilt_candidate, edits, 709).isEmpty());
}
