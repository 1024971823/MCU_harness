#include "core/AppSettings.h"
#include "BuildConfig.h"

#include <QDir>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>
#include <QStyleHints>

namespace {

QString defaultLanguageForLocale() {
    const QString loc = QLocale::system().name();
    return loc.startsWith(QStringLiteral("zh"), Qt::CaseInsensitive)
               ? QStringLiteral("zh_CN")
               : QStringLiteral("en");
}

QStringList defaultEnabledPlugins() {
    return {
        QStringLiteral("probe"),
        QStringLiteral("build"),
        QStringLiteral("peripherals"),
        QStringLiteral("watch"),
        QStringLiteral("rtos"),
        QStringLiteral("console"),
        QStringLiteral("audit"),
        QStringLiteral("engine"),
    };
}

QVariantList defaultConsoleMacros() {
    return {
        QVariantMap{
            {QStringLiteral("label"), QStringLiteral("status")},
            {QStringLiteral("payload"), QStringLiteral("status")},
            {QStringLiteral("hexMode"), false},
            {QStringLiteral("appendCrlf"), true},
        },
        QVariantMap{
            {QStringLiteral("label"), QStringLiteral("help")},
            {QStringLiteral("payload"), QStringLiteral("help")},
            {QStringLiteral("hexMode"), false},
            {QStringLiteral("appendCrlf"), true},
        },
        QVariantMap{
            {QStringLiteral("label"), QStringLiteral("Modbus 03")},
            {QStringLiteral("payload"), QStringLiteral("01 03 00 00 00 02 C4 0B")},
            {QStringLiteral("hexMode"), true},
            {QStringLiteral("appendCrlf"), false},
        },
    };
}

QString normalizeApiFormat(const QString &value) {
    const QString fmt = value.trimmed().toLower();
    if (fmt == QStringLiteral("openai_responses") ||
        fmt == QStringLiteral("responses") ||
        fmt == QStringLiteral("openai-responses")) {
        return QStringLiteral("openai_responses");
    }
    if (fmt == QStringLiteral("anthropic")) {
        return QStringLiteral("anthropic");
    }
    if (fmt == QStringLiteral("gemini")) {
        return QStringLiteral("gemini");
    }
    return QStringLiteral("openai");
}

} // namespace

AppSettings::AppSettings(bool ephemeral, QObject *parent)
    : QObject(parent)
    , m_ephemeral(ephemeral)
    , m_settings(QStringLiteral("Lannuo"), QStringLiteral("MCU Harness Studio")) {
    loadFromStorage();
}

void AppSettings::loadFromStorage() {
    m_theme = m_settings.value(QStringLiteral("appearance/theme"), QStringLiteral("dark")).toString();
    m_language = m_settings.value(QStringLiteral("appearance/language"), defaultLanguageForLocale()).toString();
    m_fontSize = qBound(10, m_settings.value(QStringLiteral("appearance/fontSize"), 13).toInt(), 20);
    m_editorFontSize = qBound(10, m_settings.value(QStringLiteral("appearance/editorFontSize"), 12).toInt(), 20);

    m_projectDir = m_settings.value(QStringLiteral("workspace/projectDir"), QString()).toString();
    m_recentProjects = m_settings.value(QStringLiteral("workspace/recentProjects")).toStringList();
    m_watchExpressions = m_settings.value(QStringLiteral("workspace/watchExpressions")).toStringList();

    m_provider = m_settings.value(QStringLiteral("agent/provider"), QStringLiteral("deepseek")).toString();
    m_model = m_settings.value(QStringLiteral("agent/model"), QString()).toString();
    m_baseUrl = m_settings.value(QStringLiteral("agent/baseUrl"), QString()).toString();
    m_apiFormat = normalizeApiFormat(m_settings.value(QStringLiteral("agent/apiFormat"), QStringLiteral("openai")).toString());
    m_reasoningEffort = normalizeReasoningEffort(m_settings.value(QStringLiteral("agent/reasoningEffort"), QStringLiteral("auto")).toString());
    m_thinkingBudget = qBound(0, m_settings.value(QStringLiteral("agent/thinkingBudget"), 0).toInt(), 65536);
    m_extraHeaders.clear(); // Custom headers may carry auth secrets; stored in engine ~/.config/mcu-harness/agent.toml (0600) only
    m_apiKey.clear(); // API keys are never persisted to QSettings; stored in engine ~/.config/mcu-harness/agent.toml (0600) only
    m_accountEmail = m_settings.value(QStringLiteral("account/email"), QString()).toString();
    m_accountGatewayUrl = m_settings.value(QStringLiteral("account/gatewayUrl"), QStringLiteral("https://api.mcuharness.dev/v1")).toString();
    m_interlockMode = m_settings.value(QStringLiteral("agent/interlockMode"), QStringLiteral("interactive")).toString();
    m_mockLlm = m_settings.value(QStringLiteral("agent/mockLlm"), false).toBool();

    m_autoStartEngine = m_settings.value(QStringLiteral("engine/autoStart"), true).toBool();
    m_telemetryIntervalMs = qBound(250, m_settings.value(QStringLiteral("engine/telemetryIntervalMs"), 1000).toInt(), 10000);

    m_sidebarVisible = m_settings.value(QStringLiteral("layout/sidebarVisible"), true).toBool();
    m_bottomPanelVisible = m_settings.value(QStringLiteral("layout/bottomPanelVisible"), false).toBool();
    m_rightPanelVisible = m_settings.value(QStringLiteral("layout/rightPanelVisible"), true).toBool();
    m_sidebarWidth = qBound(180, m_settings.value(QStringLiteral("layout/sidebarWidth"), 260).toInt(), 480);
    m_bottomPanelHeight = qBound(120, m_settings.value(QStringLiteral("layout/bottomPanelHeight"), 220).toInt(), 500);

    m_onboardingCompleted = m_settings.value(QStringLiteral("app/onboardingCompleted"), false).toBool();
    m_probeBackend = m_settings.value(QStringLiteral("hardware/probeBackend"), QStringLiteral("jlink")).toString();
    m_uartPort = m_settings.value(QStringLiteral("hardware/uartPort"), QString()).toString();
    m_uartBaudrate = m_settings.value(QStringLiteral("hardware/uartBaudrate"), 115200).toInt();
    m_autoCheckUpdates = m_settings.value(QStringLiteral("updates/autoCheck"), true).toBool();
    m_updateChannel = m_settings.value(QStringLiteral("updates/channel"), QStringLiteral("stable")).toString();
    m_updateUrl = m_settings.value(QStringLiteral("updates/url"), QStringLiteral(MCU_STUDIO_UPDATE_URL)).toString();
    m_crashUploadConsent = m_settings.value(QStringLiteral("diagnostics/crashUploadConsent"), false).toBool();
    m_rememberKey = m_settings.value(QStringLiteral("agent/rememberKey"), true).toBool();
    m_autoRefresh = m_settings.value(QStringLiteral("engine/autoRefresh"), true).toBool();

    m_enabledPlugins = m_settings.value(QStringLiteral("ui/enabledPlugins"), defaultEnabledPlugins()).toStringList();
    const int pluginsSchema = m_settings.value(QStringLiteral("ui/pluginsSchemaVersion"), 0).toInt();
    if (pluginsSchema < 2) {
        bool dirty = false;
        if (!m_enabledPlugins.contains(QStringLiteral("build"))) {
            const int probeIdx = m_enabledPlugins.indexOf(QStringLiteral("probe"));
            if (probeIdx >= 0) {
                m_enabledPlugins.insert(probeIdx + 1, QStringLiteral("build"));
            } else {
                m_enabledPlugins.prepend(QStringLiteral("build"));
            }
            dirty = true;
        }
        if (!m_enabledPlugins.contains(QStringLiteral("peripherals"))) {
            const int buildIdx = m_enabledPlugins.indexOf(QStringLiteral("build"));
            const int probeIdx = m_enabledPlugins.indexOf(QStringLiteral("probe"));
            const int insertAt = buildIdx >= 0 ? (buildIdx + 1) : (probeIdx >= 0 ? (probeIdx + 1) : 0);
            m_enabledPlugins.insert(insertAt, QStringLiteral("peripherals"));
            dirty = true;
        }
        if (dirty) {
            saveKey(QStringLiteral("ui/enabledPlugins"), m_enabledPlugins);
        }
        saveKey(QStringLiteral("ui/pluginsSchemaVersion"), 2);
    }
    m_activePlugin = m_settings.value(QStringLiteral("ui/activePlugin"), QString()).toString();
    m_pluginPanelVisible = m_settings.value(QStringLiteral("ui/pluginPanelVisible"), false).toBool();
    m_pluginPanelWidth = qBound(320, m_settings.value(QStringLiteral("ui/pluginPanelWidth"), 400).toInt(), 720);
    m_threadsPanelVisible = m_settings.value(QStringLiteral("ui/threadsPanelVisible"), true).toBool();
    m_showThinking = m_settings.value(QStringLiteral("ui/showThinking"), true).toBool();

    const QString macrosJson = m_settings.value(QStringLiteral("console/macros"), QString()).toString();
    m_consoleMacros.clear();
    if (!macrosJson.isEmpty()) {
        const QJsonDocument doc = QJsonDocument::fromJson(macrosJson.toUtf8());
        if (doc.isArray()) {
            const QJsonArray arr = doc.array();
            for (const QJsonValue &v : arr) {
                if (v.isObject()) {
                    m_consoleMacros.append(v.toObject().toVariantMap());
                }
            }
        }
    }
    if (m_consoleMacros.isEmpty()) {
        m_consoleMacros = defaultConsoleMacros();
    }
}

void AppSettings::saveKey(const QString &key, const QVariant &value) {
    if (!m_ephemeral) {
        m_settings.setValue(key, value);
    }
}

QString AppSettings::effectiveTheme() const {
    if (m_theme == QStringLiteral("light") || m_theme == QStringLiteral("dark")) {
        return m_theme;
    }
    if (QGuiApplication::styleHints()) {
        if (QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Light) {
            return QStringLiteral("light");
        }
    }
    return QStringLiteral("dark");
}

void AppSettings::setTheme(const QString &value) {
    const QString norm = (value == QStringLiteral("light") || value == QStringLiteral("system"))
                             ? value
                             : QStringLiteral("dark");
    if (m_theme != norm) {
        m_theme = norm;
        saveKey(QStringLiteral("appearance/theme"), norm);
        emit themeChanged();
    }
}

void AppSettings::setLanguage(const QString &value) {
    const QString norm = (value.startsWith(QStringLiteral("zh"), Qt::CaseInsensitive))
                             ? QStringLiteral("zh_CN")
                             : QStringLiteral("en");
    if (m_language != norm) {
        m_language = norm;
        saveKey(QStringLiteral("appearance/language"), norm);
        emit languageChanged();
    }
}

void AppSettings::setProjectDir(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_projectDir != trimmed) {
        m_projectDir = trimmed;
        saveKey(QStringLiteral("workspace/projectDir"), trimmed);
        emit projectDirChanged();
    }
}

void AppSettings::setProvider(const QString &value) {
    const QString norm = value.trimmed().isEmpty() ? QStringLiteral("deepseek") : value.trimmed();
    if (m_provider != norm) {
        m_provider = norm;
        saveKey(QStringLiteral("agent/provider"), norm);
        emit providerChanged();
    }
}

void AppSettings::setModel(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_model != trimmed) {
        m_model = trimmed;
        saveKey(QStringLiteral("agent/model"), trimmed);
        emit modelChanged();
    }
}

void AppSettings::setBaseUrl(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_baseUrl != trimmed) {
        m_baseUrl = trimmed;
        saveKey(QStringLiteral("agent/baseUrl"), trimmed);
        emit baseUrlChanged();
    }
}

void AppSettings::setApiFormat(const QString &value) {
    const QString norm = normalizeApiFormat(value);
    if (m_apiFormat != norm) {
        m_apiFormat = norm;
        saveKey(QStringLiteral("agent/apiFormat"), norm);
        emit apiFormatChanged();
    }
}

QString AppSettings::normalizeReasoningEffort(const QString &value) {
    const QString e = value.trimmed().toLower();
    if (e.isEmpty() || e == QStringLiteral("auto") || e == QStringLiteral("default")) {
        return QStringLiteral("auto");
    }
    if (e == QStringLiteral("off") || e == QStringLiteral("none") || e == QStringLiteral("disabled")) {
        return QStringLiteral("off");
    }
    if (e == QStringLiteral("low") || e == QStringLiteral("minimal")) {
        return QStringLiteral("low");
    }
    if (e == QStringLiteral("medium") || e == QStringLiteral("med")) {
        return QStringLiteral("medium");
    }
    if (e == QStringLiteral("high") || e == QStringLiteral("xhigh") || e == QStringLiteral("max")) {
        return QStringLiteral("high");
    }
    return QStringLiteral("auto");
}

void AppSettings::setReasoningEffort(const QString &value) {
    const QString norm = normalizeReasoningEffort(value);
    if (m_reasoningEffort != norm) {
        m_reasoningEffort = norm;
        saveKey(QStringLiteral("agent/reasoningEffort"), norm);
        emit reasoningEffortChanged();
    }
}

void AppSettings::setThinkingBudget(int value) {
    const int clamped = qBound(0, value, 65536);
    if (m_thinkingBudget != clamped) {
        m_thinkingBudget = clamped;
        saveKey(QStringLiteral("agent/thinkingBudget"), clamped);
        emit thinkingBudgetChanged();
    }
}

void AppSettings::setExtraHeaders(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_extraHeaders != trimmed) {
        m_extraHeaders = trimmed;
        emit extraHeadersChanged();
    }
}

void AppSettings::setApiKey(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_apiKey != trimmed) {
        m_apiKey = trimmed;
        emit apiKeyChanged();
    }
}

void AppSettings::setAccountEmail(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_accountEmail != trimmed) {
        m_accountEmail = trimmed;
        saveKey(QStringLiteral("account/email"), trimmed);
        emit accountChanged();
    }
}

void AppSettings::setAccountGatewayUrl(const QString &value) {
    const QString trimmed = value.trimmed();
    const QString next = trimmed.isEmpty() ? QStringLiteral("https://api.mcuharness.dev/v1") : trimmed;
    if (m_accountGatewayUrl != next) {
        m_accountGatewayUrl = next;
        saveKey(QStringLiteral("account/gatewayUrl"), next);
        emit accountChanged();
    }
}

void AppSettings::clearAccount() {
    if (!m_accountEmail.isEmpty()) {
        m_accountEmail.clear();
        saveKey(QStringLiteral("account/email"), QString());
        emit accountChanged();
    }
}

void AppSettings::setInterlockMode(const QString &value) {
    QString norm = value.trimmed().toLower();
    if (norm != QStringLiteral("interactive") && norm != QStringLiteral("auto_safe") && norm != QStringLiteral("read_only")) {
        norm = QStringLiteral("interactive");
    }
    if (m_interlockMode != norm) {
        m_interlockMode = norm;
        saveKey(QStringLiteral("agent/interlockMode"), norm);
        emit interlockModeChanged();
    }
}

void AppSettings::setMockLlm(bool value) {
    if (m_mockLlm != value) {
        m_mockLlm = value;
        saveKey(QStringLiteral("agent/mockLlm"), value);
        emit mockLlmChanged();
    }
}

void AppSettings::setAutoStartEngine(bool value) {
    if (m_autoStartEngine != value) {
        m_autoStartEngine = value;
        saveKey(QStringLiteral("engine/autoStart"), value);
        emit autoStartEngineChanged();
    }
}

void AppSettings::setTelemetryIntervalMs(int value) {
    const int clamped = qBound(250, value, 10000);
    if (m_telemetryIntervalMs != clamped) {
        m_telemetryIntervalMs = clamped;
        saveKey(QStringLiteral("engine/telemetryIntervalMs"), clamped);
        emit telemetryIntervalMsChanged();
    }
}

void AppSettings::setFontSize(int value) {
    const int clamped = qBound(10, value, 20);
    if (m_fontSize != clamped) {
        m_fontSize = clamped;
        saveKey(QStringLiteral("appearance/fontSize"), clamped);
        emit fontSizeChanged();
    }
}

void AppSettings::setEditorFontSize(int value) {
    const int clamped = qBound(10, value, 20);
    if (m_editorFontSize != clamped) {
        m_editorFontSize = clamped;
        saveKey(QStringLiteral("appearance/editorFontSize"), clamped);
        emit editorFontSizeChanged();
    }
}

void AppSettings::setSidebarVisible(bool value) {
    if (m_sidebarVisible != value) {
        m_sidebarVisible = value;
        saveKey(QStringLiteral("layout/sidebarVisible"), value);
        emit sidebarVisibleChanged();
    }
}

void AppSettings::setBottomPanelVisible(bool value) {
    if (m_bottomPanelVisible != value) {
        m_bottomPanelVisible = value;
        saveKey(QStringLiteral("layout/bottomPanelVisible"), value);
        emit bottomPanelVisibleChanged();
    }
}

void AppSettings::setRightPanelVisible(bool value) {
    if (m_rightPanelVisible != value) {
        m_rightPanelVisible = value;
        saveKey(QStringLiteral("layout/rightPanelVisible"), value);
        emit rightPanelVisibleChanged();
    }
}

void AppSettings::setSidebarWidth(int value) {
    const int clamped = qBound(180, value, 480);
    if (m_sidebarWidth != clamped) {
        m_sidebarWidth = clamped;
        saveKey(QStringLiteral("layout/sidebarWidth"), clamped);
        emit sidebarWidthChanged();
    }
}

void AppSettings::setBottomPanelHeight(int value) {
    const int clamped = qBound(120, value, 500);
    if (m_bottomPanelHeight != clamped) {
        m_bottomPanelHeight = clamped;
        saveKey(QStringLiteral("layout/bottomPanelHeight"), clamped);
        emit bottomPanelHeightChanged();
    }
}

void AppSettings::setOnboardingCompleted(bool value) {
    if (m_onboardingCompleted != value) {
        m_onboardingCompleted = value;
        saveKey(QStringLiteral("app/onboardingCompleted"), value);
        emit onboardingCompletedChanged();
    }
}

void AppSettings::setProbeBackend(const QString &value) {
    const QString norm = value.trimmed().isEmpty() ? QStringLiteral("jlink") : value.trimmed();
    if (m_probeBackend != norm) {
        m_probeBackend = norm;
        saveKey(QStringLiteral("hardware/probeBackend"), norm);
        emit probeBackendChanged();
    }
}

void AppSettings::setUartPort(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_uartPort != trimmed) {
        m_uartPort = trimmed;
        saveKey(QStringLiteral("hardware/uartPort"), trimmed);
        emit uartPortChanged();
    }
}

void AppSettings::setUartBaudrate(int value) {
    const int clamped = qBound(1200, value, 4000000);
    if (m_uartBaudrate != clamped) {
        m_uartBaudrate = clamped;
        saveKey(QStringLiteral("hardware/uartBaudrate"), clamped);
        emit uartBaudrateChanged();
    }
}

void AppSettings::setAutoCheckUpdates(bool value) {
    if (m_autoCheckUpdates != value) {
        m_autoCheckUpdates = value;
        saveKey(QStringLiteral("updates/autoCheck"), value);
        emit autoCheckUpdatesChanged();
    }
}

void AppSettings::setUpdateChannel(const QString &value) {
    const QString norm = value.trimmed().isEmpty() ? QStringLiteral("stable") : value.trimmed();
    if (m_updateChannel != norm) {
        m_updateChannel = norm;
        saveKey(QStringLiteral("updates/channel"), norm);
        emit updateChannelChanged();
    }
}

void AppSettings::setUpdateUrl(const QString &value) {
    const QString trimmed = value.trimmed();
    if (m_updateUrl != trimmed) {
        m_updateUrl = trimmed;
        saveKey(QStringLiteral("updates/url"), trimmed);
        emit updateUrlChanged();
    }
}

void AppSettings::setCrashUploadConsent(bool value) {
    if (m_crashUploadConsent != value) {
        m_crashUploadConsent = value;
        saveKey(QStringLiteral("diagnostics/crashUploadConsent"), value);
        emit crashUploadConsentChanged();
    }
}

void AppSettings::setRememberKey(bool value) {
    if (m_rememberKey != value) {
        m_rememberKey = value;
        saveKey(QStringLiteral("agent/rememberKey"), value);
        emit rememberKeyChanged();
    }
}

void AppSettings::setAutoRefresh(bool value) {
    if (m_autoRefresh != value) {
        m_autoRefresh = value;
        saveKey(QStringLiteral("engine/autoRefresh"), value);
        emit autoRefreshChanged();
    }
}

void AppSettings::setTestingConnection(bool testing) {
    if (m_testingConnection != testing) {
        m_testingConnection = testing;
        emit connectionTestChanged();
    }
}

void AppSettings::setConnectionTestResult(bool ok, const QString &message) {
    m_testingConnection = false;
    m_connectionTestOk = ok;
    m_connectionTestResult = message;
    emit connectionTestChanged();
}

void AppSettings::setFetchingModels(bool fetching) {
    if (m_fetchingModels != fetching) {
        m_fetchingModels = fetching;
        emit fetchedModelsChanged();
    }
}

void AppSettings::setFetchedModelsResult(const QStringList &models, const QString &error) {
    m_fetchingModels = false;
    m_fetchedModels = models;
    m_fetchedModelsError = error;
    emit fetchedModelsChanged();
}

void AppSettings::setWatchExpressions(const QStringList &value) {
    if (m_watchExpressions != value) {
        m_watchExpressions = value;
        saveKey(QStringLiteral("workspace/watchExpressions"), value);
        emit watchExpressionsChanged();
    }
}

void AppSettings::setEnabledPlugins(const QStringList &value) {
    if (m_enabledPlugins != value) {
        m_enabledPlugins = value;
        saveKey(QStringLiteral("ui/enabledPlugins"), value);
        emit enabledPluginsChanged();
    }
}

void AppSettings::setPluginEnabled(const QString &id, bool on) {
    const QString cleaned = id.trimmed();
    if (cleaned.isEmpty()) {
        return;
    }
    QStringList next = m_enabledPlugins;
    if (on) {
        if (!next.contains(cleaned)) {
            next.append(cleaned);
        }
    } else {
        next.removeAll(cleaned);
    }
    setEnabledPlugins(next);
}

void AppSettings::setActivePlugin(const QString &value) {
    const QString cleaned = value.trimmed();
    if (m_activePlugin != cleaned) {
        m_activePlugin = cleaned;
        saveKey(QStringLiteral("ui/activePlugin"), cleaned);
        emit activePluginChanged();
    }
}

void AppSettings::setPluginPanelVisible(bool value) {
    if (m_pluginPanelVisible != value) {
        m_pluginPanelVisible = value;
        saveKey(QStringLiteral("ui/pluginPanelVisible"), value);
        emit pluginPanelVisibleChanged();
    }
}

void AppSettings::setPluginPanelWidth(int value) {
    const int clamped = qBound(320, value, 720);
    if (m_pluginPanelWidth != clamped) {
        m_pluginPanelWidth = clamped;
        saveKey(QStringLiteral("ui/pluginPanelWidth"), clamped);
        emit pluginPanelWidthChanged();
    }
}

void AppSettings::setThreadsPanelVisible(bool value) {
    if (m_threadsPanelVisible != value) {
        m_threadsPanelVisible = value;
        saveKey(QStringLiteral("ui/threadsPanelVisible"), value);
        emit threadsPanelVisibleChanged();
    }
}

void AppSettings::setShowThinking(bool value) {
    if (m_showThinking != value) {
        m_showThinking = value;
        saveKey(QStringLiteral("ui/showThinking"), value);
        emit showThinkingChanged();
    }
}

void AppSettings::addRecentProject(const QString &path) {
    const QString cleaned = QDir::cleanPath(path.trimmed());
    if (cleaned.isEmpty()) {
        return;
    }
    m_recentProjects.removeAll(cleaned);
    m_recentProjects.prepend(cleaned);
    while (m_recentProjects.size() > 10) {
        m_recentProjects.removeLast();
    }
    saveKey(QStringLiteral("workspace/recentProjects"), m_recentProjects);
    emit recentProjectsChanged();
}

void AppSettings::removeRecentProject(const QString &path) {
    const QString cleaned = QDir::cleanPath(path.trimmed());
    if (cleaned.isEmpty()) {
        return;
    }
    if (m_recentProjects.removeAll(cleaned) > 0) {
        saveKey(QStringLiteral("workspace/recentProjects"), m_recentProjects);
        emit recentProjectsChanged();
    }
}

void AppSettings::clearRecentProjects() {
    if (!m_recentProjects.isEmpty()) {
        m_recentProjects.clear();
        saveKey(QStringLiteral("workspace/recentProjects"), m_recentProjects);
        emit recentProjectsChanged();
    }
}

void AppSettings::resetToDefaults() {
    if (!m_ephemeral) {
        m_settings.clear();
        m_settings.sync();
    }
    m_fetchedModels.clear();
    m_fetchedModelsError.clear();
    m_fetchingModels = false;
    loadFromStorage();
    emit themeChanged();
    emit languageChanged();
    emit projectDirChanged();
    emit providerChanged();
    emit modelChanged();
    emit baseUrlChanged();
    emit apiFormatChanged();
    emit reasoningEffortChanged();
    emit thinkingBudgetChanged();
    emit extraHeadersChanged();
    emit apiKeyChanged();
    emit accountChanged();
    emit fetchedModelsChanged();
    emit interlockModeChanged();
    emit mockLlmChanged();
    emit autoStartEngineChanged();
    emit telemetryIntervalMsChanged();
    emit fontSizeChanged();
    emit editorFontSizeChanged();
    emit sidebarVisibleChanged();
    emit bottomPanelVisibleChanged();
    emit rightPanelVisibleChanged();
    emit sidebarWidthChanged();
    emit bottomPanelHeightChanged();
    emit onboardingCompletedChanged();
    emit probeBackendChanged();
    emit uartPortChanged();
    emit uartBaudrateChanged();
    emit autoCheckUpdatesChanged();
    emit updateChannelChanged();
    emit updateUrlChanged();
    emit crashUploadConsentChanged();
    emit rememberKeyChanged();
    emit autoRefreshChanged();
    emit recentProjectsChanged();
    emit watchExpressionsChanged();
    emit enabledPluginsChanged();
    emit activePluginChanged();
    emit pluginPanelVisibleChanged();
    emit pluginPanelWidthChanged();
    emit threadsPanelVisibleChanged();
    emit showThinkingChanged();
    emit consoleMacrosChanged();
}

void AppSettings::setConsoleMacros(const QVariantList &macros) {
    m_consoleMacros = macros;
    QJsonArray arr;
    for (const QVariant &v : m_consoleMacros) {
        arr.append(QJsonObject::fromVariantMap(v.toMap()));
    }
    saveKey(QStringLiteral("console/macros"), QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact)));
    emit consoleMacrosChanged();
}

void AppSettings::addConsoleMacro(const QString &label, const QString &payload, bool hexMode, bool appendCrlf) {
    const QString lbl = label.trimmed();
    const QString pl = payload.trimmed();
    if (lbl.isEmpty() || pl.isEmpty()) {
        return;
    }
    QVariantList next = m_consoleMacros;
    next.append(QVariantMap{
        {QStringLiteral("label"), lbl},
        {QStringLiteral("payload"), pl},
        {QStringLiteral("hexMode"), hexMode},
        {QStringLiteral("appendCrlf"), appendCrlf},
    });
    setConsoleMacros(next);
}

void AppSettings::removeConsoleMacro(int index) {
    if (index < 0 || index >= m_consoleMacros.size()) {
        return;
    }
    QVariantList next = m_consoleMacros;
    next.removeAt(index);
    setConsoleMacros(next);
}

void AppSettings::sync() {
    if (!m_ephemeral) {
        m_settings.sync();
    }
}
