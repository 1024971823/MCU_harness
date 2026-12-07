#include "core/Utils.h"

#include <QBuffer>
#include <QClipboard>
#include <QDateTime>
#include <QDesktopServices>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QLocale>
#include <QMimeData>

namespace {

bool isSupportedImageExt(const QString &ext) {
    const QString e = ext.toLower();
    return e == QStringLiteral("png") || e == QStringLiteral("jpg") || e == QStringLiteral("jpeg") ||
           e == QStringLiteral("webp") || e == QStringLiteral("bmp") || e == QStringLiteral("gif");
}

QVariantMap encodeImagePayload(const QImage &srcImg, const QString &name, const QString &preferredFormat) {
    if (srcImg.isNull()) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QObject::tr("Invalid or unsupported image.")}};
    }
    QImage scaled = srcImg;
    constexpr int kMaxDim = 2048;
    if (scaled.width() > kMaxDim || scaled.height() > kMaxDim) {
        scaled = scaled.scaled(kMaxDim, kMaxDim, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    const bool useJpeg = (preferredFormat == QStringLiteral("jpg") || preferredFormat == QStringLiteral("jpeg"));
    const char *qtFmt = useJpeg ? "JPEG" : "PNG";
    const QString mime = useJpeg ? QStringLiteral("image/jpeg") : QStringLiteral("image/png");

    QByteArray encoded;
    QBuffer buf(&encoded);
    buf.open(QIODevice::WriteOnly);
    const bool saved = useJpeg ? scaled.save(&buf, qtFmt, 88) : scaled.save(&buf, qtFmt);
    if (!saved || encoded.isEmpty()) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QObject::tr("Failed to encode image.")}};
    }
    constexpr int kMaxBytes = 8 * 1024 * 1024;
    if (encoded.size() > kMaxBytes) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QObject::tr("Image exceeds 8 MB limit.")}};
    }
    const QString b64 = QString::fromLatin1(encoded.toBase64());
    const QString previewUrl = QStringLiteral("data:%1;base64,%2").arg(mime, b64);

    QVariantMap out;
    out.insert(QStringLiteral("ok"), true);
    out.insert(QStringLiteral("name"), name);
    out.insert(QStringLiteral("mime_type"), mime);
    out.insert(QStringLiteral("data_base64"), b64);
    out.insert(QStringLiteral("preview_url"), previewUrl);
    out.insert(QStringLiteral("width"), scaled.width());
    out.insert(QStringLiteral("height"), scaled.height());
    out.insert(QStringLiteral("size_bytes"), encoded.size());
    return out;
}

} // namespace

Utils::Utils(QObject *parent)
    : QObject(parent) {}

void Utils::copyToClipboard(const QString &text) const {
    if (QClipboard *cb = QGuiApplication::clipboard()) {
        cb->setText(text);
    }
}

QVariantMap Utils::readClipboardImage() const {
    const QClipboard *cb = QGuiApplication::clipboard();
    if (!cb) {
        return {{QStringLiteral("ok"), false}};
    }
    const QMimeData *md = cb->mimeData();
    if (!md) {
        return {{QStringLiteral("ok"), false}};
    }
    if (md->hasImage()) {
        const QImage img = qvariant_cast<QImage>(md->imageData());
        if (!img.isNull()) {
            const QString fname = QStringLiteral("clipboard-%1.png")
                                      .arg(QDateTime::currentDateTime().toString(QStringLiteral("HHmmss")));
            return encodeImagePayload(img, fname, QStringLiteral("png"));
        }
    }
    if (md->hasUrls()) {
        for (const QUrl &u : md->urls()) {
            if (u.isLocalFile()) {
                const QString local = u.toLocalFile();
                if (isSupportedImageExt(QFileInfo(local).suffix())) {
                    return readImageFile(local);
                }
            }
        }
    }
    return {{QStringLiteral("ok"), false}};
}

QVariantMap Utils::readImageFile(const QString &pathOrUrl) const {
    const QString local = urlToLocalFile(QUrl(pathOrUrl));
    const QString cleanPath = local.isEmpty() ? pathOrUrl.trimmed() : local;
    if (cleanPath.isEmpty()) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), tr("Empty image path.")}};
    }
    const QFileInfo fi(cleanPath);
    if (!fi.exists() || !fi.isFile()) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), tr("Image file not found.")}};
    }
    if (!isSupportedImageExt(fi.suffix())) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), tr("Unsupported image format.")}};
    }
    QImage img(fi.absoluteFilePath());
    return encodeImagePayload(img, fi.fileName(), fi.suffix().toLower());
}

QString Utils::formatBytes(qint64 bytes) const {
    if (bytes < 0) {
        return QStringLiteral("-");
    }
    if (bytes < 1024) {
        return QStringLiteral("%1 B").arg(bytes);
    }
    const double kb = static_cast<double>(bytes) / 1024.0;
    if (kb < 1024.0) {
        return QStringLiteral("%1 KB").arg(kb, 0, 'f', 1);
    }
    const double mb = kb / 1024.0;
    if (mb < 1024.0) {
        return QStringLiteral("%1 MB").arg(mb, 0, 'f', 2);
    }
    const double gb = mb / 1024.0;
    return QStringLiteral("%1 GB").arg(gb, 0, 'f', 2);
}

QString Utils::formatTimestamp(double epochSeconds) const {
    if (epochSeconds <= 0.0) {
        return QStringLiteral("-");
    }
    const qint64 msecs = static_cast<qint64>(epochSeconds * 1000.0);
    return QDateTime::fromMSecsSinceEpoch(msecs).toLocalTime().toString(QStringLiteral("yyyy-MM-dd HH:mm:ss"));
}

QString Utils::formatDurationMs(qint64 ms) const {
    if (ms < 1000) {
        return QStringLiteral("%1 ms").arg(ms);
    }
    const double s = static_cast<double>(ms) / 1000.0;
    if (s < 60.0) {
        return QStringLiteral("%1 s").arg(s, 0, 'f', 1);
    }
    const qint64 mins = ms / 60000;
    const qint64 secs = (ms % 60000) / 1000;
    return QStringLiteral("%1m %2s").arg(mins).arg(secs);
}

QString Utils::basename(const QString &path) const {
    if (path.isEmpty()) {
        return QString();
    }
    return QFileInfo(path).fileName();
}

bool Utils::fileExists(const QString &path) const {
    if (path.isEmpty()) {
        return false;
    }
    return QFileInfo::exists(path);
}

void Utils::openExternalUrl(const QUrl &url) const {
    if (url.isValid()) {
        QDesktopServices::openUrl(url);
    }
}

void Utils::openPathInFileManager(const QString &path) const {
    if (path.isEmpty()) {
        return;
    }
    QFileInfo fi(path);
    const QString target = fi.isDir() ? fi.absoluteFilePath() : fi.absolutePath();
    QDesktopServices::openUrl(QUrl::fromLocalFile(target));
}

QString Utils::urlToLocalFile(const QUrl &url) const {
    if (url.isLocalFile()) {
        return url.toLocalFile();
    }
    return url.toString();
}
