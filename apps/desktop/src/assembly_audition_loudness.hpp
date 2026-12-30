#pragma once

#include "echo/audio/assembly.hpp"
#include <QFutureWatcher>
#include <QObject>
#include <atomic>
#include <functional>
#include <memory>

/// Measures two prepared audition plans over one bounded time window, away from the UI and device.
class AssemblyAuditionLoudness final : public QObject {
  public:
    struct Match {
        bool available = false;
        qint64 start_millis = 0;
        qint64 end_millis = 0;
        float first_lufs = 0.0F;
        float alternate_lufs = 0.0F;
        float first_gain = 1.0F;
        float alternate_gain = 1.0F;
    };

    explicit AssemblyAuditionLoudness(std::function<void()> changed);
    ~AssemblyAuditionLoudness() override;
    void measure(
        echo::audio::AssemblyMixPlan first,
        echo::audio::AssemblyMixPlan alternate,
        qint64 position_millis
    );
    void clear();
    bool measuring() const {
        return watcher_ != nullptr;
    }
    const std::optional<Match>& match() const {
        return match_;
    }

  private:
    std::function<void()> changed_;
    QFutureWatcher<Match>* watcher_ = nullptr;
    std::shared_ptr<std::atomic_bool> cancellation_;
    std::optional<Match> match_;
};
