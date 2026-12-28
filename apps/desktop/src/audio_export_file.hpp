//! Atomic publication for an audio file whose destination was chosen before rendering.
#pragma once

#include <QCoreApplication>
#include <QFileInfo>
#include <QSaveFile>
#include <QTemporaryFile>

class AudioExportFile {
    Q_DECLARE_TR_FUNCTIONS(AudioExportFile)

  public:
    AudioExportFile(const QString& destination, bool replaceExisting) :
        destination_(destination), replacement_(destination),
        staged_(destination + QStringLiteral(".wave-export.XXXXXX")),
        replace_existing_(replaceExisting) {
        replacement_.setDirectWriteFallback(false);
    }

    bool open() {
        return replace_existing_ ? replacement_.open(QIODevice::WriteOnly) : staged_.open();
    }

    QFileDevice& device() {
        if (replace_existing_)
            return replacement_;
        return staged_;
    }

    bool commit() {
        if (replace_existing_)
            return replacement_.commit();
        if (!staged_.flush())
            return false;
        staged_.close();
        // A new filename was selected. A second delivery can have occupied it since.
        if (!staged_.rename(destination_))
            return false;
        staged_.setAutoRemove(false);
        return true;
    }

    void cancelWriting() {
        if (replace_existing_)
            replacement_.cancelWriting();
        else if (staged_.autoRemove() && !staged_.fileName().isEmpty())
            staged_.remove();
    }

    QString errorString() const {
        if (!replace_existing_
            && (QFileInfo::exists(destination_) || QFileInfo(destination_).isSymLink()))
            return tr(
                "A file now uses the selected name. Choose another filename and export again."
            );
        return replace_existing_ ? replacement_.errorString() : staged_.errorString();
    }

  private:
    const QString destination_;
    QSaveFile replacement_;
    QTemporaryFile staged_;
    const bool replace_existing_;
};
