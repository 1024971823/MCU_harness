#include "app/AppInfo.h"
#include "controllers/DemoSeeder.h"
#include "controllers/WorkbenchController.h"
#include "core/AppSettings.h"
#include "core/DiagnosticsService.h"
#include "core/IconProvider.h"
#include "core/LicenseManager.h"
#include "core/UpdateManager.h"
#include "core/Utils.h"

#include <QDir>
#include <QFile>
#include <QMetaObject>
#include <QPoint>
#include <QQmlApplicationEngine>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QStringList>
#include <QTest>
#include <QUrl>

namespace {

QStringList g_qmlWarnings;

void qmlSmokeMsgHandler(QtMsgType type, const QMessageLogContext &ctx, const QString &msg) {
    Q_UNUSED(ctx);
    if (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg) {
        if (msg.contains(QStringLiteral(".qml:")) || msg.contains(QStringLiteral("ReferenceError")) ||
            msg.contains(QStringLiteral("TypeError")) || msg.contains(QStringLiteral("Unable to assign")) ||
            msg.contains(QStringLiteral("Cannot assign")) || msg.contains(QStringLiteral("is not defined"))) {
            g_qmlWarnings.append(msg);
        }
    }
}

} // namespace

class TestQmlSmoke : public QObject {
    Q_OBJECT

private slots:
    void initTestCase();
    void cleanupTestCase();
    void testLoadMainAndCycleAllStates();
};

void TestQmlSmoke::initTestCase() {
    qputenv("QT_QPA_PLATFORM", QByteArrayLiteral("offscreen"));
    qputenv("QT_QUICK_BACKEND", QByteArrayLiteral("software"));
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    g_qmlWarnings.clear();
    qInstallMessageHandler(qmlSmokeMsgHandler);
}

void TestQmlSmoke::cleanupTestCase() {
    qInstallMessageHandler(nullptr);
}

void TestQmlSmoke::testLoadMainAndCycleAllStates() {
    AppSettings settings(true);
    AppInfo appInfo(true, true);
    LicenseManager license;
    UpdateManager updater;
    DiagnosticsService diagnostics;
    Utils utils;
    WorkbenchController workbench(&settings, &appInfo, &updater, &diagnostics, true);
    DemoSeeder::seed(&workbench, &updater, &diagnostics);

    qmlRegisterSingletonInstance("McuStudio", 1, 0, "AppInfo", &appInfo);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "Settings", &settings);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "Workbench", &workbench);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "License", &license);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "Updater", &updater);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "Diagnostics", &diagnostics);
    qmlRegisterSingletonInstance("McuStudio", 1, 0, "Utils", &utils);

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("icon"), new IconProvider());

    const QUrl mainUrl(QStringLiteral("qrc:/qt/qml/McuStudio/qml/Main.qml"));
    engine.load(mainUrl);

    QVERIFY2(!engine.rootObjects().isEmpty(), qPrintable(g_qmlWarnings.join(QLatin1Char('\n'))));

    QObject *root = engine.rootObjects().first();
    QQuickWindow *win = qobject_cast<QQuickWindow *>(root);
    QVERIFY(win != nullptr);
    win->resize(1440, 900);
    win->show();
    QTest::qWait(50);

    QObject *driverObj = root->findChild<QObject *>(QStringLiteral("screenshotDriver"));
    QVERIFY2(driverObj != nullptr, "screenshotDriver not found in Main.qml");

    const QStringList states = {
        QStringLiteral("agent-empty"),
        QStringLiteral("ai-unconfigured"),
        QStringLiteral("ai-connect-dialog"),
        QStringLiteral("agent-conversation"),
        QStringLiteral("agent-streaming"),
        QStringLiteral("telemetry-stacks"),
        QStringLiteral("telemetry-tasks"),
        QStringLiteral("telemetry-flow"),
        QStringLiteral("plugin-probe"),
        QStringLiteral("plugin-watch"),
        QStringLiteral("plugin-rtos"),
        QStringLiteral("plugin-console"),
        QStringLiteral("plugin-audit"),
        QStringLiteral("plugin-maximized"),
        QStringLiteral("skills"),
        QStringLiteral("plugins"),
        QStringLiteral("history"),
        QStringLiteral("approval-danger"),
        QStringLiteral("approval-diff"),
        QStringLiteral("settings-model"),
        QStringLiteral("settings-appearance"),
        QStringLiteral("license"),
        QStringLiteral("update-available"),
        QStringLiteral("onboarding-1"),
        QStringLiteral("onboarding-3"),
        QStringLiteral("palette"),
        QStringLiteral("crash"),
    };

    for (const QString &st : states) {
        QMetaObject::invokeMethod(driverObj, "gotoState", Q_ARG(QVariant, st));
        QTest::qWait(20);
    }

    // Exercise interactive API format switching on AiConnectDialog without breaking QML bindings
    QObject *aiDlg = root->property("aiConnectDialog").value<QObject *>();
    QVERIFY2(aiDlg != nullptr, "aiConnectDialog alias not found in Main.qml");
    settings.setProvider(QStringLiteral("custom"));
    settings.setApiFormat(QStringLiteral("openai"));
    QMetaObject::invokeMethod(aiDlg, "openWithTab", Q_ARG(QVariant, QStringLiteral("api")), Q_ARG(QVariant, QString()));
    QTest::qWait(50);

    QQuickItem *fmtCtrl = aiDlg->findChild<QQuickItem *>(QStringLiteral("customApiFormatControl"));
    QVERIFY2(fmtCtrl != nullptr, "customApiFormatControl not found inside AiConnectDialog");
    QVERIFY(fmtCtrl->isVisible());
    QVERIFY(fmtCtrl->width() > 90.0);

    const QPointF respPt = fmtCtrl->mapToScene(QPointF(fmtCtrl->width() * 0.375, fmtCtrl->height() * 0.5));
    QTest::mouseClick(win, Qt::LeftButton, Qt::NoModifier, respPt.toPoint());
    QTest::qWait(30);
    QCOMPARE(aiDlg->property("draftApiFormat").toString(), QStringLiteral("openai_responses"));
    QCOMPARE(fmtCtrl->property("currentValue").toString(), QStringLiteral("openai_responses"));

    const QPointF anthPt = fmtCtrl->mapToScene(QPointF(fmtCtrl->width() * 0.625, fmtCtrl->height() * 0.5));
    QTest::mouseClick(win, Qt::LeftButton, Qt::NoModifier, anthPt.toPoint());
    QTest::qWait(30);
    QCOMPARE(aiDlg->property("draftApiFormat").toString(), QStringLiteral("anthropic"));
    QCOMPARE(fmtCtrl->property("currentValue").toString(), QStringLiteral("anthropic"));

    const QPointF gemPt = fmtCtrl->mapToScene(QPointF(fmtCtrl->width() * 0.875, fmtCtrl->height() * 0.5));
    QTest::mouseClick(win, Qt::LeftButton, Qt::NoModifier, gemPt.toPoint());
    QTest::qWait(30);
    QCOMPARE(aiDlg->property("draftApiFormat").toString(), QStringLiteral("gemini"));
    QCOMPARE(fmtCtrl->property("currentValue").toString(), QStringLiteral("gemini"));

    // Programmatic change of draftApiFormat / reopen must still update SegmentedControl (binding preserved)
    aiDlg->setProperty("draftApiFormat", QStringLiteral("openai"));
    QTest::qWait(20);
    QCOMPARE(fmtCtrl->property("currentValue").toString(), QStringLiteral("openai"));
    QMetaObject::invokeMethod(aiDlg, "close");
    QTest::qWait(20);

    // Regression: long unbroken HTTP/JSON/Chinese errors must wrap cleanly without pushing Settings or Dialog UI off-screen
    const QString longErr = QStringLiteral(
        "https://very-long-unbroken-proxy.example.com/v1/responses: HTTP 404 Not Found - "
        "{\"error\":{\"message\":\"本站已停用/v1/chat/completions请改用/v1/responses接口格式错误请检查Endpoint配置与Model参数_"
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}}");
    const QString longFetchErr = QStringLiteral(
        "https://very-long-unbroken-proxy.example.com/v1/models: HTTP 502 Bad Gateway - "
        "upstream_timeout_without_spaces_12345678901234567890123456789012345678901234567890");
    settings.setConnectionTestResult(false, longErr);
    settings.setFetchedModelsResult({}, longFetchErr);

    QMetaObject::invokeMethod(driverObj, "gotoState", Q_ARG(QVariant, QStringLiteral("settings-model")));
    QTest::qWait(40);
    QObject *settingsPgObj = root->property("settingsPage").value<QObject *>();
    QVERIFY2(settingsPgObj != nullptr, "settingsPage alias not found in Main.qml");
    QQuickItem *settingsConnBanner = settingsPgObj->findChild<QQuickItem *>(QStringLiteral("settingsConnTestBanner"));
    QQuickItem *settingsFetchBanner = settingsPgObj->findChild<QQuickItem *>(QStringLiteral("settingsFetchErrorBanner"));
    QVERIFY2(settingsConnBanner != nullptr && settingsConnBanner->isVisible(), "settingsConnTestBanner not visible");
    QVERIFY2(settingsFetchBanner != nullptr && settingsFetchBanner->isVisible(), "settingsFetchErrorBanner not visible");
    QVERIFY2(settingsConnBanner->width() <= win->width() && settingsConnBanner->width() > 300.0,
             qPrintable(QStringLiteral("settingsConnBanner overflowed width=%1").arg(settingsConnBanner->width())));
    QVERIFY2(settingsConnBanner->height() > 36.0,
             qPrintable(QStringLiteral("settingsConnBanner failed to wrap height=%1").arg(settingsConnBanner->height())));
    QVERIFY2(settingsFetchBanner->width() <= win->width() && settingsFetchBanner->height() > 36.0,
             qPrintable(QStringLiteral("settingsFetchBanner invalid geometry w=%1 h=%2")
                            .arg(settingsFetchBanner->width())
                            .arg(settingsFetchBanner->height())));

    QMetaObject::invokeMethod(aiDlg, "openWithTab", Q_ARG(QVariant, QStringLiteral("api")), Q_ARG(QVariant, QString()));
    QTest::qWait(40);
    QQuickItem *dlgConnBanner = aiDlg->findChild<QQuickItem *>(QStringLiteral("dialogConnTestBanner"));
    QVERIFY2(dlgConnBanner != nullptr && dlgConnBanner->isVisible(), "dialogConnTestBanner not visible");
    QVERIFY2(dlgConnBanner->width() <= 660.0 && dlgConnBanner->height() > 36.0,
             qPrintable(QStringLiteral("dlgConnBanner invalid geometry w=%1 h=%2")
                            .arg(dlgConnBanner->width())
                            .arg(dlgConnBanner->height())));
    QMetaObject::invokeMethod(aiDlg, "close");
    settings.setConnectionTestResult(true, QString());
    settings.setFetchedModelsResult({}, QString());
    QTest::qWait(20);

    // Exercise dark & light toggle
    settings.setTheme(QStringLiteral("light"));
    QTest::qWait(20);
    settings.setTheme(QStringLiteral("dark"));
    QTest::qWait(20);

    QVERIFY2(g_qmlWarnings.isEmpty(), qPrintable(QStringLiteral("QML warnings:\n") + g_qmlWarnings.join(QLatin1Char('\n'))));
}

QTEST_MAIN(TestQmlSmoke)
#include "tst_qml_smoke.moc"
