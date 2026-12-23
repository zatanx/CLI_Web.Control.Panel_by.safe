(() => {
    'use strict';

    const body = document.body;
    const apiUrl = body.dataset.apiUrl || 'api/index.php';
    const csrfToken = body.dataset.csrfToken || '';
    const qs = (selector, root = document) => root.querySelector(selector);
    const qsa = (selector, root = document) => [...root.querySelectorAll(selector)];
    const escapeText = (value) => String(value ?? '');
    const formatBytes = (bytes) => {
        let value = Number(bytes);
        if (!Number.isFinite(value) || value <= 0) return '—';
        const units = ['B', 'KB', 'MB', 'GB', 'TB']; let index = 0;
        while (value >= 1024 && index < units.length - 1) { value /= 1024; index += 1; }
        return `${value >= 10 || index === 0 ? Math.round(value) : value.toFixed(1)} ${units[index]}`;
    };

    const confirmModal = qs('[data-confirm-modal]');
    const confirmMessage = qs('[data-confirm-message]', confirmModal || document);
    const confirmAccept = qs('[data-confirm-accept]', confirmModal || document);
    const confirmCancel = qs('[data-confirm-cancel]', confirmModal || document);
    const confirmPasswordWrap = qs('[data-confirm-password-wrap]', confirmModal || document);
    const confirmPasswordInput = qs('[data-confirm-password]', confirmModal || document);
    const credsModal = qs('[data-creds-modal]');
    const credsTitle = qs('[data-creds-title]', credsModal || document);
    const credsList = qs('[data-creds-list]', credsModal || document);
    const credsCopy = qs('[data-creds-copy]', credsModal || document);
    const credsClose = qs('[data-creds-close]', credsModal || document);

    let confirmResolve = null;
    let confirmNeedsPassword = false;
    let previousFocus = null;
    let botSettingsDirty = false;
    let toastTimer = null;
    let installedPhpVersions = ['8.3'];
    let websitesCache = [];
    let sftpCache = [];
    let activeSftpTarget = '';
    let activeSftpConnectItem = null;
    let activeWebsiteDomain = '';
    let activeJobPoll = null;
    let activeJobId = '';
    let lastCredentialsText = '';
    let nginxFilesData = { websites: [], conf_d: [], snippets: [], backups: [] };
    let nginxLoadedTarget = { type: '', name: '', content: '' };
    let extData = { php_version: '', installed_versions: [], extensions: [] };
    const extSelected = new Set();
    let activeVpnTab = 'wireguard';
    let vpnSrvCache = null;
    let lastVpnProfile = { text: '', filename: 'vpn-client.conf' };

    const showToast = (message, isError = false) => {
        const toast = qs('[data-toast]');
        if (!toast) return;
        toast.textContent = message;
        toast.classList.toggle('is-error', isError);
        toast.classList.add('show');
        if (toastTimer) window.clearTimeout(toastTimer);
        toastTimer = window.setTimeout(() => { toast.classList.remove('show'); toastTimer = null; }, 3500);
    };

    const closeConfirmModal = (confirmed) => {
        if (!confirmModal || !confirmResolve) return;
        const password = confirmPasswordInput?.value || '';
        if (confirmed && confirmNeedsPassword && !password) {
            showToast('Please enter your current Dashboard password.', true);
            confirmPasswordInput?.focus();
            return;
        }
        const resolve = confirmResolve;
        confirmResolve = null;
        confirmNeedsPassword = false;
        confirmModal.hidden = true;
        confirmModal.setAttribute('aria-hidden', 'true');
        if (confirmPasswordWrap) confirmPasswordWrap.hidden = true;
        if (confirmPasswordInput) confirmPasswordInput.value = '';
        body.classList.remove('modal-open');
        previousFocus?.focus();
        previousFocus = null;
        resolve(confirmed ? { ok: true, password } : { ok: false, password: '' });
    };

    const showConfirmModal = (message, requirePassword = false) => {
        if (!confirmModal) return Promise.resolve({ ok: window.confirm(message), password: '' });
        previousFocus = document.activeElement;
        confirmNeedsPassword = requirePassword;
        confirmMessage.textContent = message;
        if (confirmPasswordWrap) confirmPasswordWrap.hidden = !requirePassword;
        if (confirmPasswordInput) confirmPasswordInput.value = '';
        confirmModal.hidden = false;
        confirmModal.setAttribute('aria-hidden', 'false');
        body.classList.add('modal-open');
        window.requestAnimationFrame(() => (requirePassword ? confirmPasswordInput : confirmAccept)?.focus());
        return new Promise((resolve) => { confirmResolve = resolve; });
    };

    confirmAccept?.addEventListener('click', () => closeConfirmModal(true));
    confirmCancel?.addEventListener('click', () => closeConfirmModal(false));
    confirmPasswordInput?.addEventListener('keydown', (event) => { if (event.key === 'Enter') { event.preventDefault(); closeConfirmModal(true); } });
    confirmModal?.addEventListener('click', (event) => { if (event.target === confirmModal) closeConfirmModal(false); });
    document.addEventListener('keydown', (event) => {
        if (event.key === 'Escape' && confirmResolve) closeConfirmModal(false);
        if (event.key === 'Escape' && credsModal && !credsModal.hidden) closeCredsModal();
        const sftpModal = qs('[data-sftp-connect-modal]');
        if (event.key === 'Escape' && sftpModal && !sftpModal.hidden) closeSftpConnectModal();
        const vpnProfileModal = qs('[data-vpn-profile-modal]');
        if (event.key === 'Escape' && vpnProfileModal && !vpnProfileModal.hidden) closeVpnProfileModal();
    });

    const showCredsModal = (title, credentials) => {
        if (!credsModal || !credsList || !credentials) return;
        if (credsTitle) credsTitle.textContent = title;
        credsList.replaceChildren();
        const lines = [];
        Object.entries(credentials).forEach(([key, value]) => {
            const row = document.createElement('div');
            const dt = document.createElement('dt'); dt.textContent = key;
            const dd = document.createElement('dd'); dd.textContent = escapeText(value);
            row.append(dt, dd);
            credsList.appendChild(row);
            lines.push(`${key}: ${value}`);
        });
        lastCredentialsText = lines.join('\n');
        credsModal.hidden = false;
        credsModal.setAttribute('aria-hidden', 'false');
        body.classList.add('modal-open');
    };

    const closeCredsModal = () => {
        if (!credsModal) return;
        credsModal.hidden = true;
        credsModal.setAttribute('aria-hidden', 'true');
        lastCredentialsText = '';
        body.classList.remove('modal-open');
    };

    credsClose?.addEventListener('click', closeCredsModal);
    credsModal?.addEventListener('click', (event) => { if (event.target === credsModal) closeCredsModal(); });
    credsCopy?.addEventListener('click', async () => {
        if (!lastCredentialsText) return;
        try { await navigator.clipboard.writeText(lastCredentialsText); showToast('Credentials copied to clipboard.'); }
        catch { showToast('Unable to copy automatically; please select and copy manually.', true); }
    });

    qsa('[data-copy-target]').forEach((button) => button.addEventListener('click', async () => {
        const input = qs(button.dataset.copyTarget);
        if (!input?.value) return;
        try { await navigator.clipboard.writeText(input.value); showToast('Copied to clipboard.'); }
        catch { input.select(); showToast('Selected text for manual copy.'); }
    }));

    const setText = (selector, value) => { const element = qs(selector); if (element) element.textContent = escapeText(value); };
    const getPath = (object, path) => path.split('.').reduce((value, key) => value?.[key], object);

    const parseApiResponse = async (response, request) => {
        const raw = await response.text();
        let data;
        try { data = raw === '' ? {} : JSON.parse(raw); }
        catch (error) {
            console.error('[Dashboard API] Invalid JSON response', { request, status: response.status, body: raw.slice(0, 2000), error });
            throw new Error(`API returned invalid JSON (HTTP ${response.status}).`);
        }
        if (response.status === 401) {
            window.location.href = 'login.php';
            throw new Error('Session expired. Redirecting to login…');
        }
        if (!response.ok || data.status === 'error') {
            console.error('[Dashboard API] Request failed', { request, status: response.status, response: data });
            const err = new Error(data.message || `Request failed (HTTP ${response.status}).`);
            err.output = data.output || '';
            throw err;
        }
        return data;
    };

    const apiGet = async (resource, params = {}) => {
        const query = new URLSearchParams({ resource, ...params });
        const request = `GET ${apiUrl}?${query}`;
        let lastError = null;
        for (let attempt = 0; attempt < 3; attempt += 1) {
            try {
                const response = await fetch(`${apiUrl}?${query}`, { credentials: 'same-origin', headers: { Accept: 'application/json' } });
                if ((response.status === 502 || response.status === 503 || response.status === 504) && attempt < 2) {
                    await new Promise((resolve) => window.setTimeout(resolve, 900 * (attempt + 1)));
                    continue;
                }
                return await parseApiResponse(response, request);
            } catch (error) {
                lastError = error;
                if (attempt < 2 && error instanceof TypeError) {
                    await new Promise((resolve) => window.setTimeout(resolve, 900 * (attempt + 1)));
                    continue;
                }
                throw error;
            }
        }
        throw lastError;
    };

    const apiPost = async (action, target = '', confirmed = false, extra = {}) => {
        const form = new URLSearchParams({ action, target, confirmed: confirmed ? '1' : '0', csrf_token: csrfToken, ...extra });
        const request = `POST ${apiUrl}`;
        const response = await fetch(apiUrl, { method: 'POST', credentials: 'same-origin', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' }, body: form });
        return await parseApiResponse(response, request);
    };

    const populatePhpSelects = (versions, defaultVersion) => {
        installedPhpVersions = Array.isArray(versions) && versions.length ? versions : [defaultVersion || '8.3'];
        ['[data-website-add-php]', '[data-wm-php]', '[data-default-php-select]'].forEach((selector) => {
            const select = qs(selector);
            if (!select) return;
            const current = select.value;
            select.replaceChildren();
            installedPhpVersions.forEach((v) => {
                const option = document.createElement('option');
                option.value = v; option.textContent = `PHP ${v}`;
                select.appendChild(option);
            });
            if (current && installedPhpVersions.includes(current)) select.value = current;
            else if (defaultVersion && installedPhpVersions.includes(defaultVersion)) select.value = defaultVersion;
        });
    };

    const renderStatus = (data) => {
        const server = data.server || {};
        const services = data.services || {};
        const settings = data.settings || {};
        setText('[data-value="cpu"]', `${server.cpu ?? 0}%`);
        setText('[data-value="ram"]', `${server.ram ?? 0}%`);
        setText('[data-value="disk"]', `${server.disk ?? 0}%`);
        const ramCapacity = qs('[data-value="ram"]')?.closest('.metric-card')?.querySelector('small');
        const diskCapacity = qs('[data-value="disk"]')?.closest('.metric-card')?.querySelector('small');
        if (ramCapacity) ramCapacity.textContent = `Used ${formatBytes(Number(server.ram_used_kb || 0) * 1024)} / ${formatBytes(Number(server.ram_total_kb || 0) * 1024)}`;
        if (diskCapacity) diskCapacity.textContent = `Used ${formatBytes(server.disk_used_bytes)} / ${formatBytes(server.disk_total_bytes)}`;
        setText('[data-value="load"]', server.load ?? '0');
        setText('[data-load-status]', Number(server.load) > 2 ? 'Elevated' : 'Normal');
        ['cpu', 'ram', 'disk'].forEach((key) => {
            const value = Math.max(0, Math.min(100, Number(server[key] || 0)));
            const meter = qs(`[data-meter="${key}"]`);
            if (meter) { meter.style.width = `${value}%`; meter.classList.toggle('warn', value >= 80 && value < 95); meter.classList.toggle('critical', value >= 95); }
        });
        Object.entries(services).forEach(([key, value]) => {
            setText(`[data-service="${key}"]`, value);
            qsa(`[data-section-service="${key}"]`).forEach((element) => { element.textContent = String(value).toUpperCase(); element.classList.toggle('ok', value === 'running'); element.classList.toggle('bad', value !== 'running'); });
            const card = qs(`[data-service-card="${key}"]`);
            if (card) { card.classList.toggle('ok', value === 'running'); card.classList.toggle('bad', value !== 'running'); }
        });
        qsa('[data-summary]').forEach((element) => {
            const val = getPath(data, element.dataset.summary);
            element.textContent = val === undefined || val === null ? '—' : escapeText(val);
        });
        setText('[data-php-version]', data.php?.default_version || '—');
        setText('[data-php-installed]', (data.php?.installed_versions || []).join(', ') || '—');
        populatePhpSelects(data.php?.installed_versions, data.php?.default_version);
        renderPhpServices(data.php?.services || []);

        const totpDevices = Array.isArray(settings.totp_devices) ? settings.totp_devices : [];
        const totpEnabled = settings.totp_enabled === 'yes' || totpDevices.length > 0;
        setText('[data-settings-totp-status]', totpEnabled ? `Enabled (${totpDevices.length} ${totpDevices.length === 1 ? 'device' : 'devices'})` : 'Disabled');
        if (qs('[data-totp-enabled-box]')) qs('[data-totp-enabled-box]').hidden = !totpEnabled;
        const totpWrap = qs('[data-totp-devices-wrap]');
        const totpList = qs('[data-totp-devices-list]');
        if (totpWrap) totpWrap.hidden = totpDevices.length === 0;
        if (totpList) {
            totpList.replaceChildren();
            totpDevices.forEach((dev) => {
                const row = document.createElement('tr');
                [dev.name || 'Authenticator', dev.created_at || '—'].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                const td = document.createElement('td');
                const btn = document.createElement('button');
                btn.type = 'button'; btn.className = 'button button-danger button-small'; btn.textContent = 'Remove';
                btn.dataset.totpRemoveId = dev.id; btn.dataset.totpRemoveName = dev.name || dev.id;
                td.appendChild(btn); row.appendChild(td); totpList.appendChild(row);
            });
        }
        const retentionSelect = qs('[data-settings-retention]');
        if (retentionSelect && settings.backup_retention) retentionSelect.value = String(settings.backup_retention);
        const timeoutInput = qs('[data-settings-timeout]');
        if (timeoutInput && settings.session_timeout && document.activeElement !== timeoutInput) {
            timeoutInput.value = String(Math.round(Number(settings.session_timeout) / 60));
        }

        const bot = data.bot_protection || {};
        const botProvider = qs('[data-bot-provider]');
        const botSiteKey = qs('[data-bot-site-key]');
        if (!botSettingsDirty) {
            if (botProvider) botProvider.value = bot.provider || 'none';
            if (botSiteKey) botSiteKey.value = bot.site_key || '';
        }
        const botLabels = { none: 'Disabled', recaptcha_v3: 'Google reCAPTCHA v3', turnstile: 'Cloudflare Turnstile' };
        const botStatus = bot.enabled === 'yes' ? `${botLabels[bot.provider] || bot.provider} enabled` : 'Bot protection disabled';
        setText('[data-bot-status]', botStatus);
        const botSecret = qs('[data-bot-secret]');
        if (botSecret && !botSettingsDirty) botSecret.value = '';
        [botSiteKey, botSecret].forEach((element) => { if (element) element.disabled = botProvider?.value === 'none'; });

        Object.entries(server).forEach(([key, value]) => setText(`[data-info="${key}"]`, value));
        const vpnEl = qs('[data-info-vpn]');
        if (vpnEl) {
            const vpnInfo = data.vpn || { mode: 'inactive', summary: 'Inactive', section: 'vpn' };
            vpnEl.textContent = escapeText(vpnInfo.summary || 'Inactive');
            vpnEl.dataset.vpnOverviewSection = vpnInfo.section || 'vpn';
            vpnEl.setAttribute('href', `#${vpnInfo.section || 'vpn'}`);
            vpnEl.className = `badge ${vpnInfo.mode === 'server' ? 'badge-info' : vpnInfo.mode === 'client' ? 'badge-ok' : ''}`;
        }
        const score = Number(data.security?.score || 0);
        const health = qs('[data-health]');
        if (health) { const state = score >= 75 ? 'good' : score >= 60 ? 'warning' : 'critical'; health.textContent = state === 'good' ? 'Good' : state === 'warning' ? 'Warning' : 'Critical'; health.className = `health-badge ${state}`; }
        const alerts = [];
        if (Number(data.websites?.ssl_expiring || 0) > 0) alerts.push(`SSL certificates expiring soon: ${data.websites.ssl_expiring}`);
        if (Number(data.disk || server.disk || 0) >= 80) alerts.push(`Disk usage is high: ${data.disk || server.disk}%`);
        if (data.updates?.reboot_required === 'yes') alerts.push('A system reboot is required.');
        if (services.nginx !== 'running') alerts.push('Nginx is not running.');
        const alertRoot = qs('[data-alerts]');
        if (alertRoot) {
            alertRoot.replaceChildren();
            alerts.forEach((alert) => {
                const item = document.createElement('div');
                item.className = 'alert alert-warning';
                item.textContent = escapeText(alert);
                alertRoot.appendChild(item);
            });
        }
        setText('[data-last-updated]', `Updated ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    };

    const loadSnapshot = async (passive = false) => {
        const params = passive ? { passive: '1' } : {};
        try { const result = await apiGet('snapshot', params); renderStatus(result.data || {}); const events = await apiGet('events', params); renderEvents(events.data || []); }
        catch (error) { showToast(error.message, true); }
    };

    const renderEvents = (events) => {
        const root = qs('[data-events]');
        if (!root) return;
        root.replaceChildren();
        if (!events.length) { root.innerHTML = '<tr><td colspan="3" class="empty-state">No events recorded yet.</td></tr>'; return; }
        events.slice(0, 8).forEach((event) => {
            const row = document.createElement('tr');
            [event.time, event.action, event.result].forEach((value) => { const cell = document.createElement('td'); cell.textContent = escapeText(value); row.appendChild(cell); });
            root.appendChild(row);
        });
    };

    // --- Websites & SSL ---
    const openWebsiteManage = (site) => {
        const panel = qs('[data-website-manage]');
        if (!panel) return;
        activeWebsiteDomain = site.domain;
        panel.hidden = false;
        setText('[data-website-manage-title]', `Manage ${site.domain}`);
        setText('[data-website-manage-meta]', `User: ${site.user || '—'} · Root: ${site.document_root || '—'} · SFTP: ${site.sftp_enabled === 'yes' ? 'Enabled' : 'Disabled'}`);
        if (qs('[data-wm-folder]')) qs('[data-wm-folder]').value = site.web_folder || '';
        if (qs('[data-wm-php]')) qs('[data-wm-php]').value = site.php_version || installedPhpVersions[0];
        if (qs('[data-wm-upload]')) qs('[data-wm-upload]').value = site.upload_limit || '32m';
        if (qs('[data-wm-rate]')) qs('[data-wm-rate]').value = site.rate_burst || '40';
        if (qs('[data-wm-cache]')) qs('[data-wm-cache]').value = site.static_cache || 'off';
        if (qs('[data-wm-php-cfg="memory-limit"]')) qs('[data-wm-php-cfg="memory-limit"]').value = site.php_memory_limit || '256M';
        if (qs('[data-wm-php-cfg="upload-max"]')) qs('[data-wm-php-cfg="upload-max"]').value = site.php_upload_max || '32M';
        if (qs('[data-wm-php-cfg="post-max"]')) qs('[data-wm-php-cfg="post-max"]').value = site.php_post_max || '32M';
        if (qs('[data-wm-php-cfg="max-execution-time"]')) qs('[data-wm-php-cfg="max-execution-time"]').value = String(site.php_max_exec ?? 120);
        if (qs('[data-wm-php-cfg="max-input-vars"]')) qs('[data-wm-php-cfg="max-input-vars"]').value = String(site.php_max_input_vars ?? 3000);
        if (qs('[data-wm-php-cfg="max-children"]')) qs('[data-wm-php-cfg="max-children"]').value = String(site.php_max_children ?? 8);
        if (qs('[data-wm-csp]')) qs('[data-wm-csp]').value = site.csp || '';
        setText('[data-wm-access-mode]', site.access_mode || 'open');
        panel.scrollIntoView({ behavior: 'smooth', block: 'start' });
    };

    const loadWebsites = async () => {
        try {
            const result = await apiGet('websites');
            websitesCache = Array.isArray(result.data) ? result.data : [];
            const root = qs('[data-websites]');
            if (root) {
                root.replaceChildren();
                if (!websitesCache.length) { root.innerHTML = '<tr><td colspan="7" class="empty-state">No websites registered.</td></tr>'; }
                else {
                    websitesCache.forEach((site) => {
                        const row = document.createElement('tr');
                        [site.domain, site.status, site.https === 'yes' ? 'Enabled' : 'No', site.php_version, site.ssl_days < 0 ? '—' : site.ssl_days, site.document_root].forEach((value) => {
                            const cell = document.createElement('td'); cell.textContent = escapeText(value); row.appendChild(cell);
                        });
                        const actions = document.createElement('td');
                        const manageBtn = document.createElement('button');
                        manageBtn.type = 'button'; manageBtn.className = 'button button-secondary button-small'; manageBtn.textContent = 'Manage'; manageBtn.dataset.websiteManageBtn = site.domain;
                        const removeBtn = document.createElement('button');
                        removeBtn.type = 'button'; removeBtn.className = 'button button-danger button-small'; removeBtn.textContent = 'Remove'; removeBtn.dataset.websiteRemoveBtn = site.domain;
                        actions.append(manageBtn, removeBtn); row.appendChild(actions); root.appendChild(row);
                    });
                }
            }
            const sslRoot = qs('[data-ssl-list]');
            const sslSelect = qs('[data-ssl-domain]');
            if (sslRoot) {
                sslRoot.replaceChildren();
                if (!websitesCache.length) sslRoot.innerHTML = '<tr><td colspan="3" class="empty-state">No websites registered.</td></tr>';
                else websitesCache.forEach((site) => {
                    const row = document.createElement('tr');
                    [site.domain, site.https === 'yes' ? 'Enabled' : 'HTTP only', site.ssl_days < 0 ? '—' : `${site.ssl_days} days`].forEach((value) => {
                        const cell = document.createElement('td'); cell.textContent = escapeText(value); row.appendChild(cell);
                    });
                    sslRoot.appendChild(row);
                });
            }
            if (sslSelect) {
                sslSelect.replaceChildren();
                const candidates = websitesCache.filter((s) => s.https !== 'yes' && s.domain !== 'localhost' && !/^[0-9.]+$/.test(s.domain));
                if (!candidates.length) {
                    const opt = document.createElement('option'); opt.value = ''; opt.textContent = 'No eligible HTTP domains'; sslSelect.appendChild(opt);
                } else {
                    candidates.forEach((s) => { const opt = document.createElement('option'); opt.value = s.domain; opt.textContent = s.domain; sslSelect.appendChild(opt); });
                }
            }
            if (activeWebsiteDomain) {
                const updated = websitesCache.find((s) => s.domain === activeWebsiteDomain);
                if (updated) openWebsiteManage(updated);
                else if (qs('[data-website-manage]')) qs('[data-website-manage]').hidden = true;
            }
        } catch (error) { showToast(error.message, true); }
    };

    qs('[data-websites-refresh]')?.addEventListener('click', loadWebsites);
    qs('[data-ssl-refresh]')?.addEventListener('click', loadWebsites);
    qs('[data-website-manage-close]')?.addEventListener('click', () => { activeWebsiteDomain = ''; if (qs('[data-website-manage]')) qs('[data-website-manage]').hidden = true; });
    qs('[data-wm-edit-nginx-block]')?.addEventListener('click', async () => {
        if (!activeWebsiteDomain) return;
        const domain = activeWebsiteDomain;
        navigateTo('nginx');
        await loadNginxFiles();
        const typeEl = qs('[data-nginx-block-type]');
        if (typeEl) typeEl.value = 'website';
        syncNginxFileOptions(domain);
        await loadNginxBlock('website', domain);
        qs('[data-nginx-editor-panel]')?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    });
    qs('[data-websites]')?.addEventListener('click', async (event) => {
        const manageBtn = event.target.closest('button[data-website-manage-btn]');
        if (manageBtn) {
            const site = websitesCache.find((s) => s.domain === manageBtn.dataset.websiteManageBtn);
            if (site) openWebsiteManage(site);
            return;
        }
        const removeBtn = event.target.closest('button[data-website-remove-btn]');
        if (removeBtn) {
            const domain = removeBtn.dataset.websiteRemoveBtn;
            const confirmRes = await showConfirmModal(`Permanently remove website ${domain}, its files, pool, and cron jobs? (A backup will be created first.)`, true);
            if (!confirmRes.ok) return;
            removeBtn.disabled = true;
            try {
                await apiPost('website-remove', domain, true, { current_password: confirmRes.password });
                showToast(`Website ${domain} removed.`);
                if (activeWebsiteDomain === domain) { activeWebsiteDomain = ''; if (qs('[data-website-manage]')) qs('[data-website-manage]').hidden = true; }
                await loadWebsites(); await loadSnapshot();
            } catch (error) { showToast(error.message, true); }
            finally { removeBtn.disabled = false; }
        }
    });

    qs('[data-website-add-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const domain = qs('[data-website-add-domain]')?.value.trim() || '';
        const phpVersion = qs('[data-website-add-php]')?.value || installedPhpVersions[0];
        const folder = (qs('[data-website-add-folder]')?.value.trim() || '').replace(/\/+$/, '');
        if (!domain) return;
        const confirmRes = await showConfirmModal(`Create isolated website ${domain} with PHP ${phpVersion}?`);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            const res = await apiPost('website-add', domain, true, { php_version: phpVersion, folder });
            showToast(`Website ${domain} created.`);
            event.target.reset();
            if (res.credentials) showCredsModal(`Website ${domain} — SFTP Credentials`, res.credentials);
            await loadWebsites(); await loadSnapshot();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-website-root-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeWebsiteDomain) return;
        const folder = (qs('[data-wm-folder]')?.value.trim() || '').replace(/\/+$/, '');
        const confirmRes = await showConfirmModal(`Update document root of ${activeWebsiteDomain} to public/${folder || ''}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('website-root', activeWebsiteDomain, true, { folder }); showToast('Document root updated.'); await loadWebsites(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-website-php-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeWebsiteDomain) return;
        const phpVersion = qs('[data-wm-php]')?.value || '';
        const confirmRes = await showConfirmModal(`Switch ${activeWebsiteDomain} to PHP ${phpVersion}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('website-php-set', activeWebsiteDomain, true, { php_version: phpVersion }); showToast(`PHP version updated to ${phpVersion}.`); await loadWebsites(); }
        catch (error) { showToast(error.message, true); }
    });

    qsa('[data-wm-save-nginx]').forEach((btn) => btn.addEventListener('click', async () => {
        if (!activeWebsiteDomain) return;
        const key = btn.dataset.wmSaveNginx;
        const value = key === 'upload-limit' ? qs('[data-wm-upload]')?.value.trim()
            : key === 'rate-limit' ? qs('[data-wm-rate]')?.value.trim()
            : qs('[data-wm-cache]')?.value;
        const confirmRes = await showConfirmModal(`Set ${key} = ${value} for ${activeWebsiteDomain}?`);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try { await apiPost('website-nginx-set', activeWebsiteDomain, true, { key, value }); showToast('Website Nginx setting saved.'); await loadWebsites(); }
        catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    }));

    qsa('[data-wm-save-php]').forEach((btn) => btn.addEventListener('click', async () => {
        if (!activeWebsiteDomain) return;
        const key = btn.dataset.wmSavePhp;
        const value = qs(`[data-wm-php-cfg="${key}"]`)?.value.trim() || '';
        if (!value) return;
        const confirmRes = await showConfirmModal(`Update PHP ${key} = ${value} for ${activeWebsiteDomain}?`);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const res = await apiPost('website-php-config', activeWebsiteDomain, true, { key, value });
            showToast(res.output || 'Website PHP setting saved.');
            await loadWebsites();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    }));

    const renderPhpServices = (services) => {
        const root = qs('[data-php-services]');
        if (!root) return;
        root.replaceChildren();
        if (!Array.isArray(services) || !services.length) {
            root.innerHTML = '<tr><td colspan="4" class="empty-state">No PHP-FPM services detected.</td></tr>';
            return;
        }
        services.forEach((svc) => {
            const row = document.createElement('tr');
            const vTd = document.createElement('td'); vTd.textContent = `PHP ${svc.version}`; row.appendChild(vTd);
            const dTd = document.createElement('td'); dTd.textContent = svc.default === 'yes' ? 'Default' : '—'; row.appendChild(dTd);
            const sTd = document.createElement('td');
            const badge = document.createElement('span');
            badge.className = svc.state === 'running' ? 'badge badge-ok' : 'badge badge-bad';
            badge.textContent = String(svc.state || 'stopped').toUpperCase();
            sTd.appendChild(badge); row.appendChild(sTd);
            const aTd = document.createElement('td');
            const reloadBtn = document.createElement('button');
            reloadBtn.type = 'button'; reloadBtn.className = 'button button-secondary button-small'; reloadBtn.textContent = 'Reload';
            reloadBtn.dataset.phpSvcAction = 'php-fpm-reload'; reloadBtn.dataset.phpSvcVersion = svc.version;
            const restartBtn = document.createElement('button');
            restartBtn.type = 'button'; restartBtn.className = 'button button-danger button-small'; restartBtn.textContent = 'Restart';
            restartBtn.dataset.phpSvcAction = 'php-fpm-restart'; restartBtn.dataset.phpSvcVersion = svc.version;
            aTd.append(reloadBtn, restartBtn); row.appendChild(aTd);
            root.appendChild(row);
        });
    };

    qs('[data-php-services]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-php-svc-action]');
        if (!btn) return;
        const action = btn.dataset.phpSvcAction;
        const version = btn.dataset.phpSvcVersion;
        const label = action === 'php-fpm-restart'
            ? `Restart php${version}-fpm? Active PHP requests on PHP ${version} will briefly interrupt.`
            : `Validate and reload php${version}-fpm?`;
        const confirmRes = await showConfirmModal(label);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const res = await apiPost(action, version, true);
            showToast(res.output || `php${version}-fpm ${action === 'php-fpm-restart' ? 'restarted' : 'reloaded'}.`);
            if (action === 'php-fpm-restart') await new Promise((resolve) => window.setTimeout(resolve, 1600));
            await loadSnapshot();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    const accessActionSel = qs('[data-wm-access-action]');
    const accessCidrWrap = qs('[data-wm-access-cidr-wrap]');
    accessActionSel?.addEventListener('change', () => { if (accessCidrWrap) accessCidrWrap.hidden = accessActionSel.value === 'clear'; });

    qs('[data-website-access-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeWebsiteDomain) return;
        const mode = accessActionSel?.value || 'clear';
        const cidr = qs('[data-wm-access-cidr]')?.value.trim() || '';
        if (mode !== 'clear' && !cidr) { showToast('Enter an IP or CIDR address.', true); return; }
        const confirmRes = await showConfirmModal(`Apply Nginx access rule (${mode}${cidr && mode !== 'clear' ? ' ' + cidr : ''}) to ${activeWebsiteDomain}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('website-access-set', activeWebsiteDomain, true, { mode, cidr }); showToast('Access rules updated.'); await loadWebsites(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-website-csp-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeWebsiteDomain) return;
        const policy = qs('[data-wm-csp]')?.value.trim() || '';
        if (!policy) return;
        const confirmRes = await showConfirmModal(`Replace Content-Security-Policy for ${activeWebsiteDomain}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('website-csp-set', activeWebsiteDomain, true, { policy }); showToast('CSP updated.'); await loadWebsites(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-ssl-enable-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const domain = qs('[data-ssl-domain]')?.value || '';
        const email = qs('[data-ssl-email]')?.value.trim() || '';
        if (!domain) { showToast('Select an eligible HTTP domain first.', true); return; }
        const confirmRes = await showConfirmModal(`Request a Let's Encrypt HTTPS certificate for ${domain}?`);
        if (!confirmRes.ok) return;
        try {
            const res = await apiPost('ssl-enable', domain, true, { email });
            showToast(`SSL job started for ${domain}.`);
            if (res.job_id) openJobsSectionAndWatch(res.job_id);
        } catch (error) { showToast(error.message, true); }
    });

    // --- Nginx Global, Block Editor & Backups ---
    const nginxBlockTypeEl = qs('[data-nginx-block-type]');
    const nginxBlockNameWrap = qs('[data-nginx-block-name-wrap]');
    const nginxBlockNameEl = qs('[data-nginx-block-name]');
    const nginxBlockContentEl = qs('[data-nginx-block-content]');
    const nginxTestOutputEl = qs('[data-nginx-test-output]');

    const syncNginxFileOptions = (preferredName = '') => {
        if (!nginxBlockTypeEl || !nginxBlockNameEl) return;
        const type = nginxBlockTypeEl.value;
        if (nginxBlockNameWrap) nginxBlockNameWrap.hidden = type === 'main';
        const items = type === 'website' ? (nginxFilesData.websites || [])
            : type === 'conf.d' ? (nginxFilesData.conf_d || [])
            : type === 'snippets' ? (nginxFilesData.snippets || [])
            : ['nginx.conf'];
        const prev = preferredName || nginxBlockNameEl.value;
        nginxBlockNameEl.replaceChildren();
        if (!items.length) {
            const opt = document.createElement('option'); opt.value = ''; opt.textContent = 'No files available';
            nginxBlockNameEl.appendChild(opt);
            return;
        }
        items.forEach((name) => {
            const opt = document.createElement('option'); opt.value = name; opt.textContent = name;
            nginxBlockNameEl.appendChild(opt);
        });
        if (prev && items.includes(prev)) nginxBlockNameEl.value = prev;
    };

    const loadNginxFiles = async () => {
        try {
            const res = await apiGet('nginx-files');
            nginxFilesData = res.data || { websites: [], conf_d: [], snippets: [], backups: [] };
            syncNginxFileOptions();
            const root = qs('[data-nginx-backups]');
            if (root) {
                const backups = Array.isArray(nginxFilesData.backups) ? nginxFilesData.backups : [];
                root.replaceChildren();
                if (!backups.length) { root.innerHTML = '<tr><td colspan="4" class="empty-state">No Nginx backups found.</td></tr>'; }
                else backups.forEach((b) => {
                    const row = document.createElement('tr');
                    [b.name, b.created, b.size].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                    const td = document.createElement('td');
                    const btn = document.createElement('button');
                    btn.type = 'button'; btn.className = 'button button-secondary button-small'; btn.textContent = 'Restore'; btn.dataset.nginxRestore = b.name;
                    const delBtn = document.createElement('button');
                    delBtn.type = 'button'; delBtn.className = 'button button-danger button-small'; delBtn.textContent = 'Delete'; delBtn.dataset.nginxDelete = b.name;
                    td.append(btn, delBtn); row.appendChild(td); root.appendChild(row);
                });
            }
        } catch (error) { showToast(error.message, true); }
    };

    const loadNginxBlock = async (type, name) => {
        const effectiveName = type === 'main' ? 'nginx.conf' : name;
        if (!effectiveName) { showToast('Select an Nginx file first.', true); return; }
        try {
            const res = await apiGet('nginx-block', { type, name: effectiveName });
            const d = res.data || {};
            nginxLoadedTarget = { type: d.type || type, name: d.name || effectiveName, content: d.content || '' };
            if (nginxBlockContentEl) nginxBlockContentEl.value = nginxLoadedTarget.content;
            setText('[data-nginx-block-path]', `Editing: ${d.path || effectiveName}`);
            if (nginxTestOutputEl) { nginxTestOutputEl.hidden = true; nginxTestOutputEl.textContent = ''; }
            showToast(`Loaded ${effectiveName}.`);
        } catch (error) { showToast(error.message, true); }
    };

    nginxBlockTypeEl?.addEventListener('change', () => syncNginxFileOptions());
    qs('[data-nginx-block-load]')?.addEventListener('click', () => {
        const type = nginxBlockTypeEl?.value || 'website';
        const name = type === 'main' ? 'nginx.conf' : (nginxBlockNameEl?.value || '');
        loadNginxBlock(type, name);
    });
    nginxBlockContentEl?.addEventListener('keydown', (event) => {
        if (event.key === 'Tab') {
            event.preventDefault();
            const start = nginxBlockContentEl.selectionStart;
            const end = nginxBlockContentEl.selectionEnd;
            nginxBlockContentEl.value = nginxBlockContentEl.value.slice(0, start) + '    ' + nginxBlockContentEl.value.slice(end);
            nginxBlockContentEl.selectionStart = nginxBlockContentEl.selectionEnd = start + 4;
        }
    });
    qs('[data-nginx-block-revert]')?.addEventListener('click', () => {
        if (!nginxLoadedTarget.type) return;
        if (nginxBlockContentEl) nginxBlockContentEl.value = nginxLoadedTarget.content;
        if (nginxTestOutputEl) nginxTestOutputEl.hidden = true;
        showToast('Reverted unsaved editor changes.');
    });
    qs('[data-nginx-block-test]')?.addEventListener('click', async () => {
        if (!nginxLoadedTarget.type) { showToast('Load an Nginx file first.', true); return; }
        const content = nginxBlockContentEl?.value || '';
        const btn = qs('[data-nginx-block-test]');
        if (btn) btn.disabled = true;
        try {
            const res = await apiPost('nginx-block-test', '', false, { block_type: nginxLoadedTarget.type, block_name: nginxLoadedTarget.name, content });
            if (nginxTestOutputEl) { nginxTestOutputEl.textContent = res.output || 'nginx: syntax is ok'; nginxTestOutputEl.hidden = false; }
            showToast('Nginx configuration test passed.');
        } catch (error) {
            if (nginxTestOutputEl) { nginxTestOutputEl.textContent = error.output || error.message; nginxTestOutputEl.hidden = false; }
            showToast('Nginx configuration test failed. Review the error below.', true);
        } finally { if (btn) btn.disabled = false; }
    });
    qs('[data-nginx-block-save]')?.addEventListener('click', async () => {
        if (!nginxLoadedTarget.type) { showToast('Load an Nginx file first.', true); return; }
        const content = nginxBlockContentEl?.value || '';
        const confirmRes = await showConfirmModal(`Validate, backup, save, and reload Nginx for ${nginxLoadedTarget.type}/${nginxLoadedTarget.name}?`, true);
        if (!confirmRes.ok) return;
        const btn = qs('[data-nginx-block-save]');
        if (btn) btn.disabled = true;
        try {
            const res = await apiPost('nginx-block-save', '', true, {
                block_type: nginxLoadedTarget.type,
                block_name: nginxLoadedTarget.name,
                content,
                current_password: confirmRes.password,
            });
            nginxLoadedTarget.content = content;
            if (nginxTestOutputEl) { nginxTestOutputEl.textContent = res.output || 'Nginx configuration validated and reloaded.'; nginxTestOutputEl.hidden = false; }
            showToast('Nginx block saved and reloaded.');
            await loadNginxGlobal();
            await loadNginxFiles();
        } catch (error) {
            if (nginxTestOutputEl) { nginxTestOutputEl.textContent = error.output || error.message; nginxTestOutputEl.hidden = false; }
            showToast(error.message, true);
        } finally { if (btn) btn.disabled = false; }
    });
    qs('[data-nginx-backups]')?.addEventListener('click', async (event) => {
        const delBtn = event.target.closest('button[data-nginx-delete]');
        if (delBtn) {
            const name = delBtn.dataset.nginxDelete;
            const confirmRes = await showConfirmModal(`Permanently delete Nginx configuration backup ${name}?`, true);
            if (!confirmRes.ok) return;
            delBtn.disabled = true;
            try {
                await apiPost('nginx-backup-delete', name, true, { current_password: confirmRes.password });
                showToast(`Nginx backup ${name} deleted.`);
                await loadNginxFiles();
            } catch (error) { showToast(error.message, true); }
            finally { delBtn.disabled = false; }
            return;
        }
        const btn = event.target.closest('button[data-nginx-restore]');
        if (!btn) return;
        const name = btn.dataset.nginxRestore;
        const confirmRes = await showConfirmModal(`Restore Nginx configuration backup ${name}? Current config will be backed up first.`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost('nginx-restore', name, true, { current_password: confirmRes.password });
            showToast('Nginx configuration restored and reloaded.');
            await loadNginxGlobal();
            await loadNginxFiles();
            if (nginxLoadedTarget.type) await loadNginxBlock(nginxLoadedTarget.type, nginxLoadedTarget.name);
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    const loadNginxGlobal = async () => {
        try {
            const res = await apiGet('nginx-global');
            const d = res.data || {};
            setText('[data-nginx-info="version"]', d.version || '—');
            setText('[data-nginx-info="config_valid"]', d.config_valid === 'yes' ? 'VALID' : 'INVALID');
            setText('[data-nginx-info="http2"]', d.http2 || '—');
            setText('[data-nginx-info="http3"]', d.http3 || '—');
            qsa('[data-nginx-global]').forEach((el) => {
                const k = el.dataset.nginxGlobal;
                if (d[k] !== undefined && document.activeElement !== el) el.value = String(d[k]);
            });
        } catch (error) { showToast(error.message, true); }
    };
    qs('[data-nginx-refresh]')?.addEventListener('click', () => { loadNginxGlobal(); loadNginxFiles(); });
    qsa('[data-nginx-save]').forEach((btn) => btn.addEventListener('click', async () => {
        const key = btn.dataset.nginxSave;
        const value = qs(`[data-nginx-global="${key}"]`)?.value.trim() || '';
        if (!value) return;
        const confirmRes = await showConfirmModal(`Update Nginx global setting ${key} = ${value}?`);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try { await apiPost('nginx-global-set', '', true, { key, value }); showToast(`Nginx ${key} updated.`); await loadNginxGlobal(); }
        catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    }));

    // --- Default PHP ---
    qs('[data-default-php-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const value = qs('[data-default-php-select]')?.value || '';
        const confirmRes = await showConfirmModal(`Set default PHP version for new websites to PHP ${value}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('serverctl-config-set', '', true, { key: 'default-php', value }); showToast(`Default PHP updated to ${value}.`); await loadSnapshot(); }
        catch (error) { showToast(error.message, true); }
    });

    // --- Databases ---
    const loadDatabases = async () => {
        const root = qs('[data-databases]');
        if (!root) return;
        try {
            const res = await apiGet('databases');
            const list = Array.isArray(res.data) ? res.data : [];
            root.replaceChildren();
            if (!list.length) { root.innerHTML = '<tr><td colspan="4" class="empty-state">No databases registered.</td></tr>'; return; }
            list.forEach((db) => {
                const row = document.createElement('tr');
                [db.name, db.user, db.created_at].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                const td = document.createElement('td');
                const del = document.createElement('button');
                del.type = 'button'; del.className = 'button button-danger button-small'; del.textContent = 'Delete'; del.dataset.dbDelete = db.name;
                td.appendChild(del); row.appendChild(td); root.appendChild(row);
            });
        } catch (error) { showToast(error.message, true); }
    };
    qs('[data-databases-refresh]')?.addEventListener('click', loadDatabases);
    qs('[data-db-create-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const name = qs('[data-db-create-name]')?.value.trim() || '';
        if (!name) return;
        const confirmRes = await showConfirmModal(`Create MariaDB database "${name}" and a dedicated localhost user?`);
        if (!confirmRes.ok) return;
        try {
            const res = await apiPost('database-create', name, true);
            showToast(`Database ${name} created.`);
            event.target.reset();
            if (res.credentials) showCredsModal(`Database ${name} — Credentials`, res.credentials);
            await loadDatabases();
        } catch (error) { showToast(error.message, true); }
    });
    qs('[data-databases]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-db-delete]');
        if (!btn) return;
        const name = btn.dataset.dbDelete;
        const confirmRes = await showConfirmModal(`Permanently drop database "${name}" and its MariaDB user? (A backup will be created first.)`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try { await apiPost('database-remove', name, true, { current_password: confirmRes.password }); showToast(`Database ${name} removed.`); await loadDatabases(); }
        catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    // --- SFTP ---
    const sftpConnectModal = qs('[data-sftp-connect-modal]');
    const escapeXml = (value) => String(value ?? '')
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&apos;');

    const encodeFileZillaRemoteDir = (remotePath) => {
        const clean = String(remotePath || '/public').replace(/^\/+|\/+$/g, '');
        if (!clean) return '1 0';
        const encoder = typeof TextEncoder !== 'undefined' ? new TextEncoder() : null;
        const parts = clean.split('/').filter(Boolean).map((seg) => {
            const len = encoder ? encoder.encode(seg).length : seg.length;
            return `${len} ${seg}`;
        });
        return `1 0 ${parts.join(' ')}`;
    };

    const getSftpItem = (target) => sftpCache.find((entry) => (entry.target || entry.domain) === target);

    const updateSftpAddPreview = () => {
        const domainSel = qs('[data-sftp-add-domain]');
        const handleInput = qs('[data-sftp-add-handle]');
        const previewEl = qs('[data-sftp-add-preview]');
        if (!previewEl) return;
        const domain = domainSel?.value || '';
        const primary = sftpCache.find((entry) => entry.account_type === 'primary' && entry.domain === domain);
        const match = String(primary?.user || '').match(/_([a-f0-9]{6})$/);
        const digest = match ? match[1] : 'xxxxxx';
        const rawHandle = (handleInput?.value || '').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '').slice(0, 18);
        previewEl.textContent = `sftp_${rawHandle || 'user'}_${digest}`;
    };

    const populateSftpDomainSelect = () => {
        const select = qs('[data-sftp-add-domain]');
        if (!select) return;
        const current = select.value;
        const domains = [];
        sftpCache.forEach((entry) => {
            if (entry.account_type === 'primary' && entry.domain && !domains.includes(entry.domain)) domains.push(entry.domain);
        });
        select.replaceChildren();
        if (!domains.length) {
            const opt = document.createElement('option');
            opt.value = ''; opt.textContent = 'No websites available';
            select.appendChild(opt);
        } else {
            domains.forEach((domain) => {
                const opt = document.createElement('option');
                opt.value = domain; opt.textContent = domain;
                select.appendChild(opt);
            });
            if (current && domains.includes(current)) select.value = current;
        }
        updateSftpAddPreview();
    };

    const closeSftpConnectModal = () => {
        if (!sftpConnectModal) return;
        sftpConnectModal.hidden = true;
        sftpConnectModal.setAttribute('aria-hidden', 'true');
        activeSftpConnectItem = null;
        body.classList.remove('modal-open');
    };

    const openSftpConnectModal = (item) => {
        if (!sftpConnectModal || !item) return;
        activeSftpConnectItem = item;
        const port = item.port || 22;
        const remotePath = item.path || '/public';
        const authLabel = item.auth_mode === 'key-only' ? 'SSH Key Only (Password Disabled)' : 'Password + SSH Key';
        const roleLabel = item.account_type === 'additional' ? 'Additional User' : 'Primary Owner';
        setText('[data-sftp-connect-title]', `SFTP Connection Info — ${item.user}`);
        setText('[data-sftp-connect-note]', `Website: ${item.domain} · Role: ${roleLabel} · Auth: ${authLabel} · Status: ${item.enabled === 'yes' ? 'Enabled' : 'Disabled'}`);
        if (qs('[data-sc-host]')) qs('[data-sc-host]').value = escapeText(item.domain);
        if (qs('[data-sc-port]')) qs('[data-sc-port]').value = escapeText(port);
        if (qs('[data-sc-path]')) qs('[data-sc-path]').value = escapeText(remotePath);
        if (qs('[data-sc-user]')) qs('[data-sc-user]').value = escapeText(item.user);
        if (qs('[data-sc-uri]')) qs('[data-sc-uri]').value = `sftp://${item.user}@${item.domain}:${port}${remotePath}`;
        if (qs('[data-sc-cli]')) qs('[data-sc-cli]').value = `sftp -P ${port} ${item.user}@${item.domain}:${remotePath}`;
        sftpConnectModal.hidden = false;
        sftpConnectModal.setAttribute('aria-hidden', 'false');
        body.classList.add('modal-open');
    };

    qs('[data-sftp-connect-close]')?.addEventListener('click', closeSftpConnectModal);
    sftpConnectModal?.addEventListener('click', (event) => { if (event.target === sftpConnectModal) closeSftpConnectModal(); });
    qs('[data-sftp-connect-copy-all]')?.addEventListener('click', async () => {
        if (!activeSftpConnectItem) return;
        const item = activeSftpConnectItem;
        const port = item.port || 22;
        const remotePath = item.path || '/public';
        const authLabel = item.auth_mode === 'key-only' ? 'SSH Key Only' : 'Password + SSH Key';
        const text = [
            `Protocol: SFTP`,
            `Host: ${item.domain}`,
            `Port: ${port}`,
            `Username: ${item.user}`,
            `Remote Path: ${remotePath}`,
            `Auth Mode: ${authLabel}`,
            `SFTP URI: sftp://${item.user}@${item.domain}:${port}${remotePath}`,
        ].join('\n');
        try { await navigator.clipboard.writeText(text); showToast('Connection info copied to clipboard.'); }
        catch { showToast('Unable to copy automatically; please copy fields manually.', true); }
    });
    qs('[data-sftp-export-filezilla]')?.addEventListener('click', () => {
        if (!activeSftpConnectItem) return;
        const item = activeSftpConnectItem;
        const port = item.port || 22;
        const remotePath = item.path || '/public';
        const logonType = item.auth_mode === 'key-only' ? '5' : '2';
        const profileName = item.account_type === 'additional' ? `${item.domain} — ${item.user} (SFTP)` : `${item.domain} (SFTP)`;
        const xml = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            '<FileZilla3 version="3.66.0" platform="*">',
            '  <Servers>',
            '    <Server>',
            `      <Host>${escapeXml(item.domain)}</Host>`,
            `      <Port>${escapeXml(port)}</Port>`,
            '      <Protocol>1</Protocol>',
            '      <Type>0</Type>',
            `      <User>${escapeXml(item.user)}</User>`,
            `      <Logontype>${logonType}</Logontype>`,
            '      <EncodingType>Auto</EncodingType>',
            '      <BypassProxy>0</BypassProxy>',
            `      <Name>${escapeXml(profileName)}</Name>`,
            `      <RemoteDir>${escapeXml(encodeFileZillaRemoteDir(remotePath))}</RemoteDir>`,
            '      <SyncBrowsing>0</SyncBrowsing>',
            '      <DirectoryComparison>0</DirectoryComparison>',
            '    </Server>',
            '  </Servers>',
            '</FileZilla3>',
            '',
        ].join('\n');
        const blob = new Blob([xml], { type: 'application/xml;charset=utf-8' });
        const url = URL.createObjectURL(blob);
        const link = document.createElement('a');
        link.href = url;
        link.download = `filezilla-sftp-${String(item.user || item.domain || 'site').replace(/[^a-zA-Z0-9._-]/g, '_')}.xml`;
        document.body.appendChild(link);
        link.click();
        link.remove();
        window.setTimeout(() => URL.revokeObjectURL(url), 1000);
        showToast('FileZilla profile downloaded.');
    });

    const openSftpManage = (target, scrollIntoView = false) => {
        const panel = qs('[data-sftp-manage]');
        const item = getSftpItem(target);
        if (!panel || !item) return;
        activeSftpTarget = item.target || item.domain;
        panel.hidden = false;
        const keys = Array.isArray(item.keys) ? item.keys : [];
        const isAdditional = item.account_type === 'additional';
        const authLabel = item.auth_mode === 'key-only' ? 'SSH Key Only' : 'Password + SSH Key';
        const roleLabel = isAdditional ? `Additional (${item.label || item.user})` : 'Primary Owner';
        setText('[data-sftp-manage-title]', `Manage SFTP — ${item.user}`);
        setText('[data-sftp-manage-meta]', `Website: ${item.domain} · Role: ${roleLabel} · Status: ${item.enabled === 'yes' ? 'Enabled' : 'Disabled'} · Auth: ${authLabel} · Path: ${item.path || '/public'} · Port: ${item.port || 22}`);
        const removeBtn = qs('[data-sftp-manage-remove]');
        if (removeBtn) removeBtn.hidden = !isAdditional;
        const modeSelect = qs('[data-sftp-auth-mode]');
        if (modeSelect) modeSelect.value = item.auth_mode === 'key-only' ? 'key-only' : 'password+key';

        const pwForm = qs('[data-sftp-password-form]');
        const pwNote = qs('[data-sftp-password-note]');
        if (item.enabled !== 'yes') {
            if (pwForm) pwForm.hidden = true;
            if (pwNote) pwNote.textContent = 'Enable this SFTP account first to set or reset its password.';
        } else if (item.auth_mode === 'key-only') {
            if (pwForm) pwForm.hidden = true;
            if (pwNote) pwNote.textContent = 'Password login is disabled in SSH Key Only mode. Switch to Password + SSH Key to set a password.';
        } else {
            if (pwForm) { pwForm.hidden = false; pwForm.reset(); }
            if (pwNote) pwNote.textContent = 'Set a custom password (10–128 characters) or generate a random 32-character password.';
        }

        setText('[data-sftp-keys-count]', `${keys.length} / 20`);

        const keysBody = qs('[data-sftp-keys-list]');
        if (keysBody) {
            keysBody.replaceChildren();
            if (!keys.length) {
                keysBody.innerHTML = '<tr><td colspan="5" class="empty-state">No SSH public keys configured for this SFTP account.</td></tr>';
            } else {
                keys.forEach((k) => {
                    const tr = document.createElement('tr');
                    const tdLabel = document.createElement('td'); tdLabel.textContent = escapeText(k.label || 'SSH Key');
                    const tdType = document.createElement('td');
                    const typeBadge = document.createElement('span'); typeBadge.className = 'badge badge-info'; typeBadge.textContent = escapeText(k.type);
                    tdType.appendChild(typeBadge);
                    const tdFp = document.createElement('td'); tdFp.className = 'mono-cell'; tdFp.textContent = escapeText(k.fingerprint || '—');
                    const tdPreview = document.createElement('td'); tdPreview.className = 'mono-cell'; tdPreview.textContent = escapeText(k.preview || '—');
                    const tdAct = document.createElement('td');
                    const rmBtn = document.createElement('button');
                    rmBtn.type = 'button'; rmBtn.className = 'button button-danger button-small';
                    rmBtn.textContent = 'Remove';
                    rmBtn.dataset.sftpKeyRemove = k.id;
                    rmBtn.dataset.sftpKeyLabel = k.label || k.id;
                    tdAct.appendChild(rmBtn);
                    tr.append(tdLabel, tdType, tdFp, tdPreview, tdAct);
                    keysBody.appendChild(tr);
                });
            }
        }
        if (scrollIntoView) panel.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    };

    const loadSftp = async () => {
        const root = qs('[data-sftp-list]');
        if (!root) return;
        try {
            const res = await apiGet('sftp');
            const list = Array.isArray(res.data) ? res.data : [];
            sftpCache = list;
            populateSftpDomainSelect();
            root.replaceChildren();
            if (!list.length) {
                root.innerHTML = '<tr><td colspan="9" class="empty-state">No SFTP accounts configured.</td></tr>';
                const panel = qs('[data-sftp-manage]');
                if (panel) panel.hidden = true;
                activeSftpTarget = '';
                return;
            }
            list.forEach((item) => {
                const target = item.target || item.domain;
                const isAdditional = item.account_type === 'additional';
                const row = document.createElement('tr');
                const tdDomain = document.createElement('td'); tdDomain.textContent = escapeText(item.domain);
                const tdUser = document.createElement('td'); tdUser.className = 'mono-cell';
                tdUser.textContent = escapeText(item.user);
                if (isAdditional && item.label && item.label !== item.user) {
                    const sub = document.createElement('span');
                    sub.className = 'sftp-user-label';
                    sub.textContent = escapeText(item.label);
                    tdUser.appendChild(sub);
                }
                const tdRole = document.createElement('td');
                const roleBadge = document.createElement('span');
                roleBadge.className = `badge ${isAdditional ? 'badge-warn' : 'badge-info'}`;
                roleBadge.textContent = isAdditional ? 'Additional' : 'Primary';
                tdRole.appendChild(roleBadge);
                const tdPath = document.createElement('td'); tdPath.className = 'mono-cell'; tdPath.textContent = escapeText(item.path || '/public');
                const tdStatus = document.createElement('td');
                const statusBadge = document.createElement('span');
                statusBadge.className = `badge ${item.enabled === 'yes' ? 'badge-ok' : ''}`;
                statusBadge.textContent = item.enabled === 'yes' ? 'Enabled' : 'Disabled';
                tdStatus.appendChild(statusBadge);
                const tdAuth = document.createElement('td');
                const authBadge = document.createElement('span');
                authBadge.className = `badge ${item.auth_mode === 'key-only' ? 'badge-info' : ''}`;
                authBadge.textContent = item.auth_mode === 'key-only' ? 'SSH Key Only' : 'Password + Key';
                tdAuth.appendChild(authBadge);
                const tdKeys = document.createElement('td');
                const keyCount = Number(item.key_count || 0);
                const keysBadge = document.createElement('span');
                keysBadge.className = `badge ${keyCount > 0 ? 'badge-ok' : ''}`;
                keysBadge.textContent = `${keyCount} ${keyCount === 1 ? 'key' : 'keys'}`;
                tdKeys.appendChild(keysBadge);
                const tdPort = document.createElement('td'); tdPort.textContent = escapeText(item.port || 22);

                const td = document.createElement('td');
                td.className = 'sftp-actions';
                const manageBtn = document.createElement('button');
                manageBtn.type = 'button'; manageBtn.className = 'button button-primary button-small';
                manageBtn.textContent = 'Manage';
                manageBtn.dataset.sftpManageOpen = target;
                td.appendChild(manageBtn);

                const connectBtn = document.createElement('button');
                connectBtn.type = 'button'; connectBtn.className = 'button button-secondary button-small';
                connectBtn.textContent = 'Connect';
                connectBtn.dataset.sftpConnectOpen = target;
                td.appendChild(connectBtn);

                if (!isAdditional) {
                    const repairBtn = document.createElement('button');
                    repairBtn.type = 'button'; repairBtn.className = 'button button-secondary button-small';
                    repairBtn.textContent = 'Fix Permissions';
                    repairBtn.dataset.sftpAction = 'sftp-repair-permissions';
                    repairBtn.dataset.sftpTarget = item.domain;
                    td.appendChild(repairBtn);
                }

                const toggle = document.createElement('button');
                toggle.type = 'button';
                toggle.className = `button ${item.enabled === 'yes' ? 'button-secondary' : 'button-secondary'} button-small`;
                toggle.textContent = item.enabled === 'yes' ? 'Disable' : 'Enable';
                toggle.dataset.sftpAction = item.enabled === 'yes' ? 'sftp-disable' : 'sftp-enable';
                toggle.dataset.sftpTarget = target;
                td.appendChild(toggle);

                if (isAdditional) {
                    const rmBtn = document.createElement('button');
                    rmBtn.type = 'button'; rmBtn.className = 'button button-danger button-small';
                    rmBtn.textContent = 'Remove';
                    rmBtn.dataset.sftpAction = 'sftp-user-remove';
                    rmBtn.dataset.sftpTarget = target;
                    td.appendChild(rmBtn);
                }

                row.append(tdDomain, tdUser, tdRole, tdPath, tdStatus, tdAuth, tdKeys, tdPort, td);
                root.appendChild(row);
            });
            if (activeSftpTarget && getSftpItem(activeSftpTarget)) {
                openSftpManage(activeSftpTarget, false);
            } else if (activeSftpTarget) {
                const panel = qs('[data-sftp-manage]');
                if (panel) panel.hidden = true;
                activeSftpTarget = '';
            }
        } catch (error) { showToast(error.message, true); }
    };

    const runSftpRepairPermissions = async (domain, triggerBtn = null) => {
        const confirmRes = await showConfirmModal(`Repair SFTP and Nginx upload permissions (and additional user ACLs) for ${domain}?`);
        if (!confirmRes.ok) return;
        if (triggerBtn) triggerBtn.disabled = true;
        try {
            await apiPost('sftp-repair-permissions', domain, true);
            showToast(`Permissions repaired for ${domain}.`);
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { if (triggerBtn) triggerBtn.disabled = false; }
    };

    const removeSftpExtraUser = async (username, triggerBtn = null) => {
        const item = getSftpItem(username);
        const confirmRes = await showConfirmModal(`Permanently remove additional SFTP user ${username}${item?.domain ? ` (${item.domain})` : ''}? Its Linux account, SSH keys, and ACLs will be deleted.`);
        if (!confirmRes.ok) return;
        if (triggerBtn) triggerBtn.disabled = true;
        try {
            await apiPost('sftp-user-remove', username, true);
            showToast(`Additional SFTP user ${username} removed.`);
            if (activeSftpTarget === username) {
                const panel = qs('[data-sftp-manage]');
                if (panel) panel.hidden = true;
                activeSftpTarget = '';
            }
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { if (triggerBtn) triggerBtn.disabled = false; }
    };

    qs('[data-sftp-refresh]')?.addEventListener('click', loadSftp);
    qs('[data-sftp-add-toggle]')?.addEventListener('click', () => {
        const panel = qs('[data-sftp-add-panel]');
        if (!panel) return;
        panel.hidden = !panel.hidden;
        if (!panel.hidden) {
            populateSftpDomainSelect();
            qs('[data-sftp-add-handle]')?.focus();
        }
    });
    qsa('[data-sftp-add-cancel]').forEach((btn) => btn.addEventListener('click', () => {
        const panel = qs('[data-sftp-add-panel]');
        if (panel) panel.hidden = true;
    }));
    qs('[data-sftp-add-domain]')?.addEventListener('change', updateSftpAddPreview);
    qs('[data-sftp-add-handle]')?.addEventListener('input', updateSftpAddPreview);
    qs('[data-sftp-add-pw-mode]')?.addEventListener('change', (event) => {
        const wrap = qs('[data-sftp-add-pw-wrap]');
        const isCustom = event.target.value === 'custom';
        if (wrap) wrap.hidden = !isCustom;
        const pw1 = qs('[data-sftp-add-pw]');
        const pw2 = qs('[data-sftp-add-pw-confirm]');
        if (pw1) { pw1.required = isCustom; if (!isCustom) pw1.value = ''; }
        if (pw2) { pw2.required = isCustom; if (!isCustom) pw2.value = ''; }
    });

    qs('[data-sftp-add-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const domain = (qs('[data-sftp-add-domain]')?.value || '').trim();
        const handle = (qs('[data-sftp-add-handle]')?.value || '').trim().toLowerCase();
        const label = (qs('[data-sftp-add-label]')?.value || '').trim();
        const folder = (qs('[data-sftp-add-folder]')?.value || '').trim().replace(/^\/+|\/+$/g, '');
        const pwMode = qs('[data-sftp-add-pw-mode]')?.value || 'auto';
        const pw1 = qs('[data-sftp-add-pw]')?.value || '';
        const pw2 = qs('[data-sftp-add-pw-confirm]')?.value || '';
        if (!domain) { showToast('Select a website first.', true); return; }
        if (!/^[a-z][a-z0-9_-]{1,17}$/.test(handle)) { showToast('Handle must be 2–18 lowercase letters, digits, hyphens, or underscores starting with a letter.', true); return; }
        if (pwMode === 'custom') {
            if (pw1.length < 10 || pw1.length > 128) { showToast('Custom password must be 10–128 characters.', true); return; }
            if (pw1 !== pw2) { showToast('Custom password and confirmation do not match.', true); return; }
        }
        const pathLabel = folder ? `/public/${folder}` : '/public';
        const confirmRes = await showConfirmModal(`Create additional SFTP user "${handle}" for ${domain} (path: ${pathLabel})?`);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            const payload = { handle, label, folder, password_mode: pwMode };
            if (pwMode === 'custom') {
                payload.sftp_password = pw1;
                payload.sftp_password_confirm = pw2;
            }
            const res = await apiPost('sftp-user-add', domain, true, payload);
            showToast(`Additional SFTP user created for ${domain}.`);
            event.target.reset();
            const wrap = qs('[data-sftp-add-pw-wrap]');
            if (wrap) wrap.hidden = true;
            const addPanel = qs('[data-sftp-add-panel]');
            if (addPanel) addPanel.hidden = true;
            if (res.credentials) showCredsModal(`Additional SFTP Credentials — ${domain}`, res.credentials);
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-sftp-manage-close]')?.addEventListener('click', () => {
        const panel = qs('[data-sftp-manage]');
        if (panel) panel.hidden = true;
        activeSftpTarget = '';
    });
    qs('[data-sftp-manage-connect]')?.addEventListener('click', () => {
        const item = getSftpItem(activeSftpTarget);
        if (item) openSftpConnectModal(item);
    });
    qsa('[data-sftp-manage-repair]').forEach((btn) => btn.addEventListener('click', () => {
        const item = getSftpItem(activeSftpTarget);
        if (item?.domain) runSftpRepairPermissions(item.domain, btn);
    }));
    qs('[data-sftp-manage-remove]')?.addEventListener('click', (event) => {
        const item = getSftpItem(activeSftpTarget);
        if (item?.account_type === 'additional') removeSftpExtraUser(item.user, event.currentTarget);
    });

    qs('[data-sftp-list]')?.addEventListener('click', async (event) => {
        const manageBtn = event.target.closest('button[data-sftp-manage-open]');
        if (manageBtn) {
            openSftpManage(manageBtn.dataset.sftpManageOpen, true);
            return;
        }
        const connectBtn = event.target.closest('button[data-sftp-connect-open]');
        if (connectBtn) {
            const item = getSftpItem(connectBtn.dataset.sftpConnectOpen);
            if (item) openSftpConnectModal(item);
            return;
        }
        const btn = event.target.closest('button[data-sftp-action]');
        if (!btn) return;
        const action = btn.dataset.sftpAction;
        const target = btn.dataset.sftpTarget;
        if (action === 'sftp-repair-permissions') {
            await runSftpRepairPermissions(target, btn);
            return;
        }
        if (action === 'sftp-user-remove') {
            await removeSftpExtraUser(target, btn);
            return;
        }
        const item = getSftpItem(target);
        const displayName = item?.user || target;
        const label = action === 'sftp-disable'
            ? `Disable SFTP for ${displayName}?`
            : action === 'sftp-enable'
                ? (item?.auth_mode === 'key-only'
                    ? `Enable SFTP for ${displayName} in SSH Key Only mode?`
                    : `Enable SFTP and generate a new password for ${displayName}?`)
                : `Reset SFTP password for ${displayName}?`;
        const confirmRes = await showConfirmModal(label);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const res = await apiPost(action, target, true);
            showToast('SFTP updated.');
            if (res.credentials) showCredsModal(`SFTP Credentials — ${displayName}`, res.credentials);
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-sftp-auth-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeSftpTarget) return;
        const item = getSftpItem(activeSftpTarget);
        const mode = qs('[data-sftp-auth-mode]')?.value || 'password+key';
        const modeText = mode === 'key-only' ? 'SSH Key Only (disables password login)' : 'Password + SSH Key';
        const confirmRes = await showConfirmModal(`Change SFTP authentication mode for ${item?.user || activeSftpTarget} to ${modeText}?`);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('sftp-auth-mode', activeSftpTarget, true, { mode });
            showToast(`Authentication mode updated to ${mode}.`);
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-sftp-password-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeSftpTarget) return;
        const item = getSftpItem(activeSftpTarget);
        const pw1 = qs('[data-sftp-custom-pw]')?.value || '';
        const pw2 = qs('[data-sftp-custom-pw-confirm]')?.value || '';
        if (pw1.length < 10 || pw1.length > 128) { showToast('Custom password must be 10–128 characters.', true); return; }
        if (pw1 !== pw2) { showToast('Password and confirmation do not match.', true); return; }
        const confirmRes = await showConfirmModal(`Set custom SFTP password for ${item?.user || activeSftpTarget}?`);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('sftp-password-set', activeSftpTarget, true, { sftp_password: pw1, sftp_password_confirm: pw2 });
            showToast(`Custom SFTP password updated for ${item?.user || activeSftpTarget}.`);
            event.target.reset();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-sftp-random-pw]')?.addEventListener('click', async (event) => {
        if (!activeSftpTarget) return;
        const item = getSftpItem(activeSftpTarget);
        const displayName = item?.user || activeSftpTarget;
        const confirmRes = await showConfirmModal(`Generate a new random SFTP password for ${displayName}?`);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget;
        btn.disabled = true;
        try {
            const res = await apiPost('sftp-password', activeSftpTarget, true);
            showToast('Random SFTP password generated.');
            if (res.credentials) showCredsModal(`SFTP Credentials — ${displayName}`, res.credentials);
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-sftp-key-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!activeSftpTarget) return;
        const item = getSftpItem(activeSftpTarget);
        const labelInput = qs('[data-sftp-key-label]');
        const keyInput = qs('[data-sftp-key-value]');
        const label = (labelInput?.value || '').trim();
        const publicKey = (keyInput?.value || '').trim();
        if (!publicKey) { showToast('Paste an OpenSSH public key first.', true); keyInput?.focus(); return; }
        const confirmRes = await showConfirmModal(`Add this SSH public key to SFTP account ${item?.user || activeSftpTarget}?`);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('sftp-key-add', activeSftpTarget, true, { label, public_key: publicKey });
            showToast('SSH public key added.');
            event.target.reset();
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-sftp-keys-list]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-sftp-key-remove]');
        if (!btn || !activeSftpTarget) return;
        const item = getSftpItem(activeSftpTarget);
        const keyId = btn.dataset.sftpKeyRemove;
        const keyLabel = btn.dataset.sftpKeyLabel || keyId;
        const confirmRes = await showConfirmModal(`Remove SSH key "${keyLabel}" (${keyId}) from ${item?.user || activeSftpTarget}?`);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost('sftp-key-remove', activeSftpTarget, true, { key_id: keyId });
            showToast('SSH public key removed.');
            await loadSftp();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    // --- Firewall ---
    const loadFirewall = async () => {
        const root = qs('[data-firewall-rules]');
        if (!root) return;
        try {
            const res = await apiGet('firewall');
            const rules = Array.isArray(res.data?.rules) ? res.data.rules : [];
            root.replaceChildren();
            if (!rules.length) { root.innerHTML = '<tr><td colspan="5" class="empty-state">No UFW rules found.</td></tr>'; return; }
            rules.forEach((rule) => {
                const row = document.createElement('tr');
                [rule.number, rule.to, rule.action, rule.from].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                const td = document.createElement('td');
                if (rule.protected === 'yes') {
                    const badge = document.createElement('span'); badge.className = 'badge badge-info'; badge.textContent = 'Protected';
                    td.appendChild(badge);
                } else {
                    const del = document.createElement('button');
                    del.type = 'button'; del.className = 'button button-danger button-small'; del.textContent = 'Delete';
                    del.dataset.fwDelete = String(rule.number); del.dataset.fwLabel = `${rule.to} (${rule.from})`;
                    td.appendChild(del);
                }
                row.appendChild(td); root.appendChild(row);
            });
        } catch (error) { showToast(error.message, true); }
    };
    qs('[data-firewall-refresh]')?.addEventListener('click', loadFirewall);
    qs('[data-firewall-add-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const port = qs('[data-fw-port]')?.value.trim() || '';
        const protocol = qs('[data-fw-protocol]')?.value || 'tcp';
        const source = qs('[data-fw-source]')?.value.trim() || 'any';
        const confirmRes = await showConfirmModal(`Allow ${port}/${protocol} from ${source}?`);
        if (!confirmRes.ok) return;
        try { await apiPost('firewall-add', '', true, { port, protocol, source }); showToast('Firewall rule added.'); event.target.reset(); await loadFirewall(); }
        catch (error) { showToast(error.message, true); }
    });
    qs('[data-firewall-rules]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-fw-delete]');
        if (!btn) return;
        const num = btn.dataset.fwDelete;
        const confirmRes = await showConfirmModal(`Delete UFW rule #${num} (${btn.dataset.fwLabel})?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try { await apiPost('firewall-remove', num, true, { current_password: confirmRes.password }); showToast('Firewall rule deleted.'); await loadFirewall(); }
        catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    // --- Backups ---
    const loadBackups = async () => {
        const root = qs('[data-backups]');
        if (!root) return;
        try {
            const result = await apiGet('backups');
            const backups = Array.isArray(result.data) ? result.data : [];
            root.replaceChildren();
            if (!backups.length) { root.innerHTML = '<tr><td colspan="4" class="empty-state">No backups found.</td></tr>'; return; }
            backups.sort((left, right) => String(right.created).localeCompare(String(left.created)));
            backups.forEach((backup) => {
                const row = document.createElement('tr');
                [backup.name, formatBytes(backup.size), backup.created].forEach((value) => { const cell = document.createElement('td'); cell.textContent = escapeText(value); row.appendChild(cell); });
                const actions = document.createElement('td');
                if (/^serverctl-(website|database)-.+\.tar\.gz$/.test(backup.name)) {
                    const restoreBtn = document.createElement('button');
                    restoreBtn.type = 'button'; restoreBtn.className = 'button button-secondary button-small'; restoreBtn.textContent = 'Restore'; restoreBtn.dataset.backupRestore = backup.name;
                    actions.appendChild(restoreBtn);
                }
                const delBtn = document.createElement('button');
                delBtn.type = 'button'; delBtn.className = 'button button-danger button-small'; delBtn.textContent = 'Delete'; delBtn.dataset.backupDelete = backup.name;
                actions.appendChild(delBtn); row.appendChild(actions); root.appendChild(row);
            });
        } catch (error) { root.innerHTML = '<tr><td colspan="4" class="empty-state">Unable to load backups.</td></tr>'; showToast(error.message, true); }
    };
    qs('[data-backup-refresh]')?.addEventListener('click', loadBackups);
    qs('[data-backups]')?.addEventListener('click', async (event) => {
        const restoreBtn = event.target.closest('button[data-backup-restore]');
        if (restoreBtn) {
            const name = restoreBtn.dataset.backupRestore;
            const confirmRes = await showConfirmModal(`Restore backup ${name}? Existing website or database data will be replaced.`, true);
            if (!confirmRes.ok) return;
            restoreBtn.disabled = true;
            try {
                const res = await apiPost('backup-restore', name, true, { current_password: confirmRes.password });
                showToast('Restore job started.');
                if (res.job_id) openJobsSectionAndWatch(res.job_id);
            } catch (error) { showToast(error.message, true); }
            finally { restoreBtn.disabled = false; }
            return;
        }
        const delBtn = event.target.closest('button[data-backup-delete]');
        if (!delBtn) return;
        const name = delBtn.dataset.backupDelete || '';
        const confirmRes = await showConfirmModal(`Permanently delete backup ${name}?`, true);
        if (!confirmRes.ok) return;
        delBtn.disabled = true;
        try { await apiPost('backup-delete', name, true, { current_password: confirmRes.password }); showToast('Backup deleted.'); await loadBackups(); }
        catch (error) { showToast(error.message, true); }
        finally { delBtn.disabled = false; }
    });

    // --- Background Jobs ---
    const stopJobPoll = () => { if (activeJobPoll) { window.clearInterval(activeJobPoll); activeJobPoll = null; } };
    const statusBadgeClass = (status) => status === 'SUCCESS' ? 'badge badge-ok' : status === 'FAILED' ? 'badge badge-bad' : 'badge badge-warn';

    const loadJobLog = async (id) => {
        const panel = qs('[data-job-log-panel]');
        if (!panel || !id) return;
        activeJobId = id;
        panel.hidden = false;
        try {
            const res = await apiGet('job-log', { id, limit: '500' });
            const d = res.data || {};
            setText('[data-job-log-title]', `Job ${d.id || id} — ${d.action || ''}`);
            setText('[data-job-log-meta]', `Status: ${d.status || 'UNKNOWN'} · Exit: ${d.exit_code ?? '—'} · Target: ${d.target || '—'}`);
            setText('[data-job-log-output]', (d.lines || []).join('\n') || 'Waiting for job output…');
            if (d.status !== 'QUEUED' && d.status !== 'RUNNING') {
                stopJobPoll();
                loadJobs();
                loadSnapshot(true);
            }
        } catch (error) { setText('[data-job-log-output]', error.message); stopJobPoll(); }
    };

    const watchJob = (id) => {
        stopJobPoll();
        loadJobLog(id);
        activeJobPoll = window.setInterval(() => loadJobLog(id), 3000);
    };

    const loadJobs = async () => {
        const root = qs('[data-jobs-list]');
        if (!root) return;
        try {
            const res = await apiGet('jobs');
            const jobs = Array.isArray(res.data) ? res.data : [];
            root.replaceChildren();
            if (!jobs.length) { root.innerHTML = '<tr><td colspan="7" class="empty-state">No background jobs yet.</td></tr>'; return; }
            jobs.forEach((job) => {
                const row = document.createElement('tr');
                [job.id, job.action, job.target || '—'].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                const statusTd = document.createElement('td');
                const badge = document.createElement('span'); badge.className = statusBadgeClass(job.status); badge.textContent = job.status;
                statusTd.appendChild(badge); row.appendChild(statusTd);
                [job.exit_code, job.started_at || job.created_at || '—'].forEach((v) => { const td = document.createElement('td'); td.textContent = escapeText(v); row.appendChild(td); });
                const actTd = document.createElement('td');
                const viewBtn = document.createElement('button');
                viewBtn.type = 'button'; viewBtn.className = 'button button-secondary button-small'; viewBtn.textContent = 'View Log'; viewBtn.dataset.jobView = job.id;
                actTd.appendChild(viewBtn); row.appendChild(actTd); root.appendChild(row);
            });
        } catch (error) { showToast(error.message, true); }
    };

    qs('[data-jobs-refresh]')?.addEventListener('click', loadJobs);
    qs('[data-job-log-close]')?.addEventListener('click', () => { stopJobPoll(); activeJobId = ''; if (qs('[data-job-log-panel]')) qs('[data-job-log-panel]').hidden = true; });
    qs('[data-jobs-list]')?.addEventListener('click', (event) => {
        const btn = event.target.closest('button[data-job-view]');
        if (btn) watchJob(btn.dataset.jobView);
    });

    // --- Cron ---
    let cronJobs = [];
    const cronForm = qs('[data-cron-form]');
    const cronMode = qs('[data-cron-mode]');
    const cronWebsiteFields = qs('[data-cron-website-fields]');
    const cronCommandFields = qs('[data-cron-command-fields]');
    const cronSchedule = qs('[data-cron-schedule]');
    const cronCustomSchedule = qs('[data-cron-custom-schedule]');
    const cronEditId = qs('[data-cron-edit-id]');
    const cronFormTitle = qs('[data-cron-form-title]');
    const cronCancel = qs('[data-cron-cancel]');
    const cronScheduleValue = () => cronSchedule?.value === 'custom' ? (cronCustomSchedule?.value || '').trim() : (cronSchedule?.value || '');
    const syncCronSchedule = () => { if (cronCustomSchedule) cronCustomSchedule.hidden = cronSchedule?.value !== 'custom'; };
    const syncCronMode = () => {
        const isCmd = cronMode?.value === 'command';
        if (cronWebsiteFields) cronWebsiteFields.hidden = isCmd;
        if (cronCommandFields) cronCommandFields.hidden = !isCmd;
        const wInput = qs('[data-cron-website]');
        const sInput = qs('[data-cron-script]');
        const uInput = qs('[data-cron-user]');
        const cInput = qs('[data-cron-command]');
        if (wInput) wInput.required = !isCmd;
        if (sInput) sInput.required = !isCmd;
        if (uInput) uInput.required = isCmd;
        if (cInput) cInput.required = isCmd;
    };
    const populateCronWebsiteOptions = () => {
        const list = qs('[data-cron-website-options]');
        if (!list) return;
        list.replaceChildren();
        (Array.isArray(websitesCache) ? websitesCache : []).forEach((site) => {
            if (!site?.domain) return;
            const opt = document.createElement('option');
            opt.value = site.domain;
            list.appendChild(opt);
        });
    };
    cronSchedule?.addEventListener('change', syncCronSchedule);
    cronMode?.addEventListener('change', syncCronMode);

    const renderCronDetails = async (job) => {
        const panel = qs('[data-cron-details]');
        if (!panel) return;
        panel.hidden = false;
        setText('[data-cron-detail-description]', job.description || 'No description');
        setText('[data-cron-detail-user]', `#${job.id} / ${job.user} (${job.type || 'system'})`);
        setText('[data-cron-detail-status]', job.status);
        setText('[data-cron-detail-schedule]', job.schedule);
        setText('[data-cron-detail-command]', job.command);
        setText('[data-cron-detail-last]', `${job.last_run || '—'} / ${job.last_exit_code || '—'}`);
        setText('[data-cron-detail-next]', job.next_run || '—');
        try {
            const result = await apiGet('cron-logs', { id: String(job.id), limit: '100' });
            setText('[data-cron-logs]', (result.data || []).join('\n') || 'No log entries.');
        } catch (error) { setText('[data-cron-logs]', error.message); }
    };

    const beginCronEdit = (job) => {
        const useWebsiteScript = job.type === 'website' && Boolean(job.editable_script);
        if (cronEditId) cronEditId.value = String(job.id);
        if (cronMode) {
            cronMode.value = useWebsiteScript ? 'website' : 'command';
            cronMode.disabled = true;
        }
        syncCronMode();
        if (cronFormTitle) {
            cronFormTitle.textContent = useWebsiteScript
                ? `Edit Website Cron Job #${job.id}`
                : `Edit ${job.type === 'system' ? 'System' : 'Website'} Cron Job #${job.id}`;
        }
        if (cronCancel) cronCancel.hidden = false;
        const userInput = qs('[data-cron-user]');
        if (useWebsiteScript) {
            if (qs('[data-cron-website]')) qs('[data-cron-website]').value = job.website || '';
            if (qs('[data-cron-script]')) qs('[data-cron-script]').value = job.editable_script || '';
            if (userInput) userInput.readOnly = false;
        } else {
            if (userInput) {
                userInput.value = job.user || 'root';
                userInput.readOnly = job.type === 'website';
            }
            if (qs('[data-cron-command]')) qs('[data-cron-command]').value = job.command || '';
        }
        if (qs('[data-cron-description]')) qs('[data-cron-description]').value = job.description || '';
        if (qs('[data-cron-enabled]')) qs('[data-cron-enabled]').checked = job.enabled === 'yes';
        const preset = [...(cronSchedule?.options || [])].find((option) => option.value === job.schedule);
        if (cronSchedule) cronSchedule.value = preset ? job.schedule : 'custom';
        if (cronCustomSchedule) cronCustomSchedule.value = preset ? '' : job.schedule;
        syncCronSchedule();
        cronForm?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    };

    const resetCronForm = () => {
        cronForm?.reset();
        if (cronEditId) cronEditId.value = '';
        if (cronMode) { cronMode.value = 'website'; cronMode.disabled = false; }
        const userInput = qs('[data-cron-user]');
        if (userInput) { userInput.value = 'root'; userInput.readOnly = false; }
        if (cronFormTitle) cronFormTitle.textContent = 'Add Cron Job';
        if (cronSchedule) cronSchedule.value = '*/5 * * * *';
        if (cronCancel) cronCancel.hidden = true;
        syncCronMode();
        syncCronSchedule();
    };

    const renderCron = (data, status) => {
        cronJobs = Array.isArray(data.jobs) ? data.jobs : [];
        populateCronWebsiteOptions();
        const summary = data.summary || {};
        qsa('[data-cron-summary]').forEach((element) => { element.textContent = String(summary[element.dataset.cronSummary] ?? 0); });
        const service = status?.service ? `${String(status.service).toUpperCase()}: ${String(status.state || 'stopped').toUpperCase()}` : 'Unavailable';
        setText('[data-cron-service]', service);
        const root = qs('[data-cron-jobs]');
        if (!root) return;
        root.replaceChildren();
        if (!cronJobs.length) { root.innerHTML = '<tr><td colspan="7" class="empty-state">No Cron jobs configured.</td></tr>'; return; }
        cronJobs.forEach((job) => {
            const row = document.createElement('tr');
            const tdId = document.createElement('td'); tdId.textContent = escapeText(job.id);
            const tdUser = document.createElement('td'); tdUser.className = 'mono-cell'; tdUser.textContent = escapeText(job.user);
            const tdType = document.createElement('td');
            const typeBadge = document.createElement('span');
            typeBadge.className = `badge ${job.type === 'system' ? 'badge-warn' : 'badge-info'}`;
            typeBadge.textContent = job.type === 'system' ? 'System' : 'Website';
            tdType.appendChild(typeBadge);
            const tdSchedule = document.createElement('td'); tdSchedule.className = 'mono-cell'; tdSchedule.textContent = escapeText(job.schedule);
            const tdStatus = document.createElement('td');
            const statusBadge = document.createElement('span');
            statusBadge.className = `badge ${job.enabled === 'yes' ? 'badge-ok' : ''}`;
            statusBadge.textContent = escapeText(job.status);
            tdStatus.appendChild(statusBadge);
            const tdLast = document.createElement('td'); tdLast.textContent = escapeText(job.last_run || '—');
            const actions = document.createElement('td'); actions.className = 'cron-actions';
            const addAction = (label, action, danger = false) => { const button = document.createElement('button'); button.type = 'button'; button.className = `button ${danger ? 'button-danger' : 'button-secondary'} button-small`; button.textContent = label; button.dataset.cronAction = action; button.dataset.cronId = String(job.id); actions.appendChild(button); };
            addAction('View', 'view');
            addAction('Edit', 'edit');
            addAction(job.enabled === 'yes' ? 'Disable' : 'Enable', job.enabled === 'yes' ? 'disable' : 'enable');
            addAction('Run Now', 'run');
            addAction('Delete', 'delete', true);
            row.append(tdId, tdUser, tdType, tdSchedule, tdStatus, tdLast, actions);
            root.appendChild(row);
        });
    };

    const loadCron = async () => {
        try { const [jobs, status] = await Promise.all([apiGet('cron'), apiGet('cron-status')]); renderCron(jobs.data || {}, status.data || {}); }
        catch (error) { showToast(error.message, true); }
    };
    qs('[data-cron-detail-close]')?.addEventListener('click', () => { const panel = qs('[data-cron-details]'); if (panel) panel.hidden = true; });
    qs('[data-cron-refresh]')?.addEventListener('click', loadCron);
    cronCancel?.addEventListener('click', resetCronForm);
    qs('[data-cron-jobs]')?.addEventListener('click', async (event) => {
        const button = event.target.closest('button[data-cron-action]');
        if (!button) return;
        const job = cronJobs.find((item) => String(item.id) === button.dataset.cronId);
        if (!job) return;
        const action = button.dataset.cronAction;
        if (action === 'view') { await renderCronDetails(job); return; }
        if (action === 'edit') { beginCronEdit(job); return; }
        const apiAction = `cron-${action}`;
        const isSystem = job.type === 'system';
        const message = action === 'delete'
            ? `This ${isSystem ? 'System' : 'Website'} Cron job (#${job.id}) will be permanently removed. Continue?`
            : action === 'run'
                ? `Run ${isSystem ? 'System' : 'Website'} Cron job #${job.id} now?`
                : `${action[0].toUpperCase()}${action.slice(1)} ${isSystem ? 'System' : 'Website'} Cron job #${job.id}?`;
        const confirmRes = await showConfirmModal(message, isSystem);
        if (!confirmRes.ok) return;
        button.disabled = true;
        try {
            const extra = isSystem ? { job_type: 'system', current_password: confirmRes.password } : {};
            await apiPost(apiAction, button.dataset.cronId, true, extra);
            showToast('Cron action completed.');
            await loadCron();
        } catch (error) { showToast(error.message, true); }
        finally { button.disabled = false; }
    });
    cronForm?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const id = cronEditId?.value || '';
        const mode = cronMode?.value || 'website';
        const schedule = cronScheduleValue();
        const description = qs('[data-cron-description]')?.value.trim() || '';
        const enabled = qs('[data-cron-enabled]')?.checked ? 'yes' : 'no';
        if (!schedule) { showToast('Schedule is required.', true); return; }

        if (mode === 'website') {
            const extra = {
                website: qs('[data-cron-website]')?.value.trim() || '',
                schedule,
                script: (qs('[data-cron-script]')?.value.trim() || '').replace(/^\/+|\/+$/g, ''),
                description,
                enabled,
            };
            if (!extra.website || !extra.script) { showToast('Website, schedule and script are required.', true); return; }
            const action = id ? 'cron-edit-website' : 'cron-add-website';
            const confirmRes = await showConfirmModal(id ? `Save changes to Website Cron job #${id}?` : 'Create this Website Cron job?');
            if (!confirmRes.ok) return;
            try { await apiPost(action, id, true, extra); showToast('Cron job saved.'); resetCronForm(); await loadCron(); }
            catch (error) { showToast(error.message, true); }
            return;
        }

        const user = qs('[data-cron-user]')?.value.trim() || '';
        const command = qs('[data-cron-command]')?.value.trim() || '';
        if (!user || !command) { showToast('Linux user, schedule, and command are required.', true); return; }
        const action = id ? 'cron-edit' : 'cron-add-system';
        const confirmRes = await showConfirmModal(
            id ? `Save changes to Cron job #${id} (runs as ${user})?` : `Create new System Cron job running as ${user}?`,
            true,
        );
        if (!confirmRes.ok) return;
        try {
            await apiPost(action, id, true, { user, schedule, command, description, enabled, current_password: confirmRes.password });
            showToast('Cron job saved.');
            resetCronForm();
            await loadCron();
        } catch (error) { showToast(error.message, true); }
    });
    syncCronMode();
    syncCronSchedule();

    // --- Settings & 2FA ---
    qs('[data-totp-generate]')?.addEventListener('click', async () => {
        const deviceName = qs('[data-totp-device-name]')?.value.trim() || '';
        try {
            const res = await apiPost('totp-setup', '', false, { device_name: deviceName });
            const d = res.data || {};
            setText('[data-totp-setup-label]', d.device_name || 'Authenticator');
            if (qs('[data-totp-qr]')) qs('[data-totp-qr]').src = d.qr_svg || '';
            if (qs('[data-totp-secret-display]')) qs('[data-totp-secret-display]').value = d.secret || '';
            if (qs('[data-totp-uri-display]')) qs('[data-totp-uri-display]').value = d.uri || '';
            if (qs('[data-totp-setup-box]')) qs('[data-totp-setup-box]').hidden = false;
            showToast(`2FA QR code generated for ${d.device_name || 'device'}. Scan and verify below.`);
        } catch (error) { showToast(error.message, true); }
    });

    qs('[data-totp-enable-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const totpCode = qs('[data-totp-verify-code]')?.value.trim() || '';
        const currentPassword = qs('[data-totp-enable-password]')?.value || '';
        if (!totpCode || !currentPassword) return;
        try {
            await apiPost('totp-add', '', true, { totp_code: totpCode, current_password: currentPassword });
            showToast('Authenticator device verified and added.');
            event.target.reset();
            if (qs('[data-totp-device-name]')) qs('[data-totp-device-name]').value = '';
            if (qs('[data-totp-setup-box]')) qs('[data-totp-setup-box]').hidden = true;
            await loadSnapshot();
        } catch (error) { showToast(error.message, true); }
    });

    qs('[data-totp-devices-list]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-totp-remove-id]');
        if (!btn) return;
        const id = btn.dataset.totpRemoveId;
        const name = btn.dataset.totpRemoveName;
        const confirmRes = await showConfirmModal(`Remove authenticator device "${name}"?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost('totp-remove', id, true, { current_password: confirmRes.password });
            showToast(`Authenticator device "${name}" removed.`);
            await loadSnapshot();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-totp-disable]')?.addEventListener('click', async () => {
        const confirmRes = await showConfirmModal('Disable Two-Factor Authentication and remove ALL enrolled devices?', true);
        if (!confirmRes.ok) return;
        try { await apiPost('totp-disable', '', true, { current_password: confirmRes.password }); showToast('All 2FA devices removed.'); await loadSnapshot(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-password-change-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const current_password = qs('[data-pw-current]')?.value || '';
        const new_password = qs('[data-pw-new]')?.value || '';
        const confirm_password = qs('[data-pw-confirm]')?.value || '';
        if (new_password !== confirm_password) { showToast('New password and confirmation do not match.', true); return; }
        const confirmRes = await showConfirmModal('Update the Dashboard administrator password?');
        if (!confirmRes.ok) return;
        try {
            await apiPost('password-change', '', true, { current_password, new_password, confirm_password });
            showToast('Dashboard password updated.');
            event.target.reset();
        } catch (error) { showToast(error.message, true); }
    });

    qs('[data-session-timeout-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const mins = Number(qs('[data-settings-timeout]')?.value || 30);
        const seconds = Math.round(mins * 60);
        if (!Number.isFinite(seconds) || seconds < 300 || seconds > 7200) { showToast('Session timeout must be between 5 and 120 minutes.', true); return; }
        const confirmRes = await showConfirmModal(`Set session idle timeout to ${mins} minutes?`);
        if (!confirmRes.ok) return;
        try { await apiPost('dashboard-config-set', '', true, { key: 'session-timeout', value: String(seconds) }); showToast('Session timeout saved.'); await loadSnapshot(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-retention-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const value = qs('[data-settings-retention]')?.value || '30';
        const confirmRes = await showConfirmModal(`Set automatic backup retention to ${value} days?`);
        if (!confirmRes.ok) return;
        try { await apiPost('serverctl-config-set', '', true, { key: 'backup-retention', value }); showToast('Backup retention saved.'); await loadSnapshot(); }
        catch (error) { showToast(error.message, true); }
    });

    qs('[data-enable-readonly]')?.addEventListener('click', async () => {
        const confirmRes = await showConfirmModal('Enable Read-Only mode? All web changes will be blocked until disabled over SSH (sudo serverctl dashboard read-only off).', true);
        if (!confirmRes.ok) return;
        try { await apiPost('dashboard-config-set', '', true, { key: 'read-only', value: '1', current_password: confirmRes.password }); showToast('Read-Only mode enabled. Reloading…'); window.setTimeout(() => window.location.reload(), 1000); }
        catch (error) { showToast(error.message, true); }
    });

    // --- Logs & Bot Protection ---
    const loadLogs = async () => {
        try { const type = qs('[data-log-type]')?.value || 'nginx-error'; const result = await apiGet('logs', { type, limit: '100', search: '' }); setText('[data-logs]', (result.data || []).join('\n') || 'No log entries.'); }
        catch (error) { showToast(error.message, true); }
    };

    const botProvider = qs('[data-bot-provider]');
    const botSiteKey = qs('[data-bot-site-key]');
    const botSecret = qs('[data-bot-secret]');
    const botSave = qs('[data-bot-save]');
    const syncBotFields = () => { const disabled = botProvider?.value === 'none'; [botSiteKey, botSecret].forEach((el) => { if (el) el.disabled = disabled; }); };
    [botProvider, botSiteKey, botSecret].forEach((el) => el?.addEventListener('input', () => { botSettingsDirty = true; syncBotFields(); }));
    botProvider?.addEventListener('change', () => { botSettingsDirty = true; syncBotFields(); });
    botSave?.addEventListener('click', async () => {
        const provider = botProvider?.value || 'none';
        const siteKey = provider === 'none' ? '' : (botSiteKey?.value || '').trim();
        const secret = provider === 'none' ? '' : (botSecret?.value || '');
        if (provider !== 'none' && (!siteKey || !secret)) { showToast('Enter both the site key and secret key.', true); return; }
        const confirmRes = await showConfirmModal(botSave.dataset.confirm || 'Save Bot Protection settings?');
        if (!confirmRes.ok) return;
        botSave.disabled = true;
        try { await apiPost('bot-protection-set', '', true, { provider, site_key: siteKey, secret }); showToast('Bot Protection settings saved.'); botSettingsDirty = false; await loadSnapshot(); }
        catch (error) { showToast(error.message, true); }
        finally { botSave.disabled = false; }
    });

    // --- Extensions ---
    const updateExtSelectedButton = () => {
        const btn = qs('[data-ext-install-selected]');
        if (!btn) return;
        const count = extSelected.size;
        btn.textContent = `Install Selected (${count})`;
        btn.disabled = count === 0;
    };

    const renderExtensions = () => {
        const root = qs('[data-ext-list]');
        if (!root) return;
        const list = Array.isArray(extData.extensions) ? extData.extensions : [];
        const categoryFilter = qs('[data-ext-category]')?.value || 'all';
        const searchTerm = (qs('[data-ext-search]')?.value || '').trim().toLowerCase();
        const installedCount = list.filter((e) => e.installed === 'yes').length;
        setText('[data-ext-summary]', `PHP ${extData.php_version || '—'} · ${installedCount} / ${list.length} installed`);

        const filtered = list.filter((e) => {
            if (categoryFilter !== 'all' && e.category !== categoryFilter) return false;
            if (searchTerm) {
                const hay = `${e.id} ${e.name} ${e.category} ${e.package} ${e.description}`.toLowerCase();
                if (!hay.includes(searchTerm)) return false;
            }
            return true;
        });

        root.replaceChildren();
        if (!filtered.length) {
            root.innerHTML = '<tr><td colspan="7" class="empty-state">No matching PHP extensions found.</td></tr>';
            updateExtSelectedButton();
            return;
        }
        filtered.forEach((ext) => {
            const isInstalled = ext.installed === 'yes';
            if (isInstalled) extSelected.delete(ext.id);
            const row = document.createElement('tr');

            const tdSel = document.createElement('td');
            if (!isInstalled) {
                const cb = document.createElement('input');
                cb.type = 'checkbox';
                cb.checked = extSelected.has(ext.id);
                cb.dataset.extCheck = ext.id;
                cb.setAttribute('aria-label', `Select ${ext.id}`);
                tdSel.appendChild(cb);
            } else {
                tdSel.textContent = '✓';
                tdSel.className = 'muted';
            }

            const tdName = document.createElement('td');
            const nameStrong = document.createElement('strong');
            nameStrong.textContent = escapeText(ext.name);
            const idSub = document.createElement('span');
            idSub.className = 'sftp-user-label mono-cell';
            idSub.textContent = escapeText(ext.id);
            tdName.append(nameStrong, idSub);

            const tdCat = document.createElement('td');
            const catBadge = document.createElement('span');
            catBadge.className = 'badge badge-info';
            catBadge.textContent = escapeText(ext.category);
            tdCat.appendChild(catBadge);

            const tdPkg = document.createElement('td');
            tdPkg.className = 'mono-cell';
            tdPkg.textContent = escapeText(ext.package);

            const tdStatus = document.createElement('td');
            const stBadge = document.createElement('span');
            stBadge.className = `badge ${isInstalled ? 'badge-ok' : ''}`;
            stBadge.textContent = isInstalled ? 'Installed' : 'Available';
            tdStatus.appendChild(stBadge);

            const tdDesc = document.createElement('td');
            tdDesc.className = 'ext-desc-cell';
            tdDesc.textContent = escapeText(ext.description);

            const tdAct = document.createElement('td');
            const btn = document.createElement('button');
            btn.type = 'button';
            if (isInstalled) {
                btn.className = 'button button-danger button-small';
                btn.textContent = 'Remove';
                btn.dataset.extAction = 'ext-remove';
            } else {
                btn.className = 'button button-primary button-small';
                btn.textContent = 'Install';
                btn.dataset.extAction = 'ext-install';
            }
            btn.dataset.extId = ext.id;
            tdAct.appendChild(btn);

            row.append(tdSel, tdName, tdCat, tdPkg, tdStatus, tdDesc, tdAct);
            root.appendChild(row);
        });
        updateExtSelectedButton();
    };

    const loadExtensions = async (requestedVersion = '') => {
        const root = qs('[data-ext-list]');
        if (!root) return;
        const verSelect = qs('[data-ext-php-version]');
        const version = requestedVersion || verSelect?.value || '';
        try {
            const res = await apiGet('extensions', version ? { php_version: version } : {});
            extData = res.data || { php_version: version, installed_versions: [], extensions: [] };
            if (verSelect) {
                const versions = Array.isArray(extData.installed_versions) && extData.installed_versions.length
                    ? extData.installed_versions
                    : (extData.php_version ? [extData.php_version] : installedPhpVersions);
                verSelect.replaceChildren();
                versions.forEach((v) => {
                    const opt = document.createElement('option');
                    opt.value = v; opt.textContent = `PHP ${v}`;
                    verSelect.appendChild(opt);
                });
                if (extData.php_version && versions.includes(extData.php_version)) verSelect.value = extData.php_version;
            }
            extSelected.clear();
            renderExtensions();
        } catch (error) { showToast(error.message, true); }
    };

    qs('[data-ext-refresh]')?.addEventListener('click', () => loadExtensions());
    qs('[data-ext-php-version]')?.addEventListener('change', (event) => loadExtensions(event.target.value));
    qs('[data-ext-category]')?.addEventListener('change', renderExtensions);
    qs('[data-ext-search]')?.addEventListener('input', renderExtensions);

    qs('[data-ext-list]')?.addEventListener('change', (event) => {
        const cb = event.target.closest('input[data-ext-check]');
        if (!cb) return;
        const id = cb.dataset.extCheck;
        if (cb.checked) extSelected.add(id);
        else extSelected.delete(id);
        updateExtSelectedButton();
    });

    qs('[data-ext-list]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-ext-action]');
        if (!btn) return;
        const action = btn.dataset.extAction;
        const extId = btn.dataset.extId;
        const ver = extData.php_version || qs('[data-ext-php-version]')?.value || '';
        if (!ver || !extId) return;
        const label = action === 'ext-remove'
            ? `Remove PHP ${ver} extension "${extId}" and reload php${ver}-fpm?`
            : `Install PHP ${ver} extension "${extId}" in the background and reload php${ver}-fpm?`;
        const confirmRes = await showConfirmModal(label, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const res = await apiPost(action, ver, true, { extensions: extId, current_password: confirmRes.password });
            showToast(res.message || 'Extension job started.');
            if (res.job_id) openJobsSectionAndWatch(res.job_id);
            else await loadExtensions(ver);
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-ext-install-selected]')?.addEventListener('click', async (event) => {
        const ids = [...extSelected];
        const ver = extData.php_version || qs('[data-ext-php-version]')?.value || '';
        if (!ids.length || !ver) return;
        const confirmRes = await showConfirmModal(`Install ${ids.length} extension(s) for PHP ${ver} (${ids.join(', ')}) in the background?`, true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget;
        btn.disabled = true;
        try {
            const res = await apiPost('ext-install', ver, true, { extensions: ids.join(','), current_password: confirmRes.password });
            showToast(res.message || 'Extension installation started.');
            extSelected.clear();
            updateExtSelectedButton();
            if (res.job_id) openJobsSectionAndWatch(res.job_id);
            else await loadExtensions(ver);
        } catch (error) { showToast(error.message, true); }
        finally { updateExtSelectedButton(); }
    });

    // --- VPN Clients ---
    const switchVpnTab = (tab) => {
        activeVpnTab = tab;
        qsa('[data-vpn-tab]').forEach((btn) => {
            const active = btn.dataset.vpnTab === tab;
            btn.classList.toggle('button-primary', active);
            btn.classList.toggle('button-ghost', !active);
        });
        qsa('[data-vpn-tab-panel]').forEach((panel) => {
            panel.hidden = panel.dataset.vpnTabPanel !== tab;
        });
    };
    qsa('[data-vpn-tab]').forEach((btn) => btn.addEventListener('click', () => switchVpnTab(btn.dataset.vpnTab)));

    const renderVpnBadge = (provider, installed, activeText, isGood) => {
        const badge = qs(`[data-vpn-badge="${provider}"]`);
        if (badge) {
            badge.className = `badge ${installed ? (isGood ? 'badge-ok' : 'badge-info') : ''}`;
            badge.textContent = installed ? 'Installed' : 'Not installed';
        }
        const stat = qs(`[data-vpn-stat="${provider}"]`);
        if (stat) stat.textContent = activeText;
        const wrap = qs(`[data-vpn-install-wrap="${provider}"]`);
        if (wrap) wrap.hidden = installed;
    };

    const loadVpn = async () => {
        try {
            const res = await apiGet('vpn');
            const d = res.data || {};
            const wg = d.wireguard || { installed: 'no', profiles: [] };
            const ts = d.tailscale || { installed: 'no', state: 'Stopped', ip: '', hostname: '', peers: [] };
            const ovpn = d.openvpn || { installed: 'no', profiles: [] };

            const wgProfiles = Array.isArray(wg.profiles) ? wg.profiles : [];
            const wgActive = wgProfiles.filter((p) => p.state === 'running').length;
            renderVpnBadge('wireguard', wg.installed === 'yes', wg.installed === 'yes' ? `${wgActive} / ${wgProfiles.length} active` : 'Not installed', wgActive > 0);

            const tsRunning = ts.state === 'Running';
            renderVpnBadge('tailscale', ts.installed === 'yes', ts.installed === 'yes' ? (ts.state || 'Stopped') : 'Not installed', tsRunning);
            setText('[data-vpn-ts-ip-mini]', ts.ip ? `Tailscale IP: ${ts.ip}` : 'Zero-config WireGuard mesh VPN');

            const ovpnProfiles = Array.isArray(ovpn.profiles) ? ovpn.profiles : [];
            const ovpnActive = ovpnProfiles.filter((p) => p.state === 'running').length;
            renderVpnBadge('openvpn', ovpn.installed === 'yes', ovpn.installed === 'yes' ? `${ovpnActive} / ${ovpnProfiles.length} active` : 'Not installed', ovpnActive > 0);

            // Render WireGuard table
            const wgBody = qs('[data-vpn-wg-list]');
            if (wgBody) {
                wgBody.replaceChildren();
                if (!wgProfiles.length) {
                    wgBody.innerHTML = '<tr><td colspan="8" class="empty-state">No WireGuard profiles configured.</td></tr>';
                } else {
                    wgProfiles.forEach((p) => {
                        const row = document.createElement('tr');
                        const tdIf = document.createElement('td'); tdIf.className = 'mono-cell'; tdIf.textContent = escapeText(p.interface);
                        const tdSt = document.createElement('td');
                        const sb = document.createElement('span'); sb.className = `badge ${p.state === 'running' ? 'badge-ok' : ''}`; sb.textContent = p.state === 'running' ? 'Running' : 'Stopped';
                        tdSt.appendChild(sb);
                        const tdBoot = document.createElement('td'); tdBoot.textContent = p.autostart === 'yes' ? 'On' : 'Off';
                        const tdAddr = document.createElement('td'); tdAddr.className = 'mono-cell'; tdAddr.textContent = escapeText(p.address || '—');
                        const tdEp = document.createElement('td'); tdEp.className = 'mono-cell'; tdEp.textContent = escapeText(p.endpoint || '—');
                        const tdAllow = document.createElement('td'); tdAllow.className = 'mono-cell'; tdAllow.textContent = escapeText(p.allowed_ips || '—');
                        const tdHs = document.createElement('td');
                        tdHs.textContent = p.state === 'running'
                            ? `${p.handshake || 'Waiting…'} · ↓${formatBytes(p.rx_bytes)} ↑${formatBytes(p.tx_bytes)}`
                            : '—';
                        const tdAct = document.createElement('td'); tdAct.className = 'sftp-actions';
                        const toggleBtn = document.createElement('button');
                        toggleBtn.type = 'button'; toggleBtn.className = `button ${p.state === 'running' ? 'button-secondary' : 'button-primary'} button-small`;
                        toggleBtn.textContent = p.state === 'running' ? 'Stop' : 'Start';
                        toggleBtn.dataset.vpnAction = p.state === 'running' ? 'vpn-wg-down' : 'vpn-wg-up';
                        toggleBtn.dataset.vpnTarget = p.name;
                        const bootBtn = document.createElement('button');
                        bootBtn.type = 'button'; bootBtn.className = 'button button-secondary button-small';
                        bootBtn.textContent = p.autostart === 'yes' ? 'Boot Off' : 'Boot On';
                        bootBtn.dataset.vpnAction = 'vpn-wg-autostart';
                        bootBtn.dataset.vpnTarget = p.name;
                        bootBtn.dataset.vpnMode = p.autostart === 'yes' ? 'off' : 'on';
                        const delBtn = document.createElement('button');
                        delBtn.type = 'button'; delBtn.className = 'button button-danger button-small'; delBtn.textContent = 'Delete';
                        delBtn.dataset.vpnAction = 'vpn-wg-delete'; delBtn.dataset.vpnTarget = p.name;
                        tdAct.append(toggleBtn, bootBtn, delBtn);
                        row.append(tdIf, tdSt, tdBoot, tdAddr, tdEp, tdAllow, tdHs, tdAct);
                        wgBody.appendChild(row);
                    });
                }
            }

            // Render Tailscale details & peers
            setText('[data-vpn-ts="installed"]', ts.installed === 'yes' ? 'Yes' : 'No');
            setText('[data-vpn-ts="state"]', ts.state || '—');
            setText('[data-vpn-ts="ip"]', ts.ip || '—');
            setText('[data-vpn-ts="hostname"]', ts.hostname || '—');
            const peersBody = qs('[data-vpn-ts-peers]');
            if (peersBody) {
                const peers = Array.isArray(ts.peers) ? ts.peers : [];
                peersBody.replaceChildren();
                if (!peers.length) {
                    peersBody.innerHTML = '<tr><td colspan="5" class="empty-state">No Tailscale peers detected.</td></tr>';
                } else {
                    peers.forEach((peer) => {
                        const row = document.createElement('tr');
                        const tdH = document.createElement('td'); tdH.textContent = escapeText(peer.hostname || peer.dns_name || '—');
                        const tdIp = document.createElement('td'); tdIp.className = 'mono-cell'; tdIp.textContent = escapeText(peer.ip || '—');
                        const tdOs = document.createElement('td'); tdOs.textContent = escapeText(peer.os || '—');
                        const tdOn = document.createElement('td');
                        const ob = document.createElement('span'); ob.className = `badge ${peer.online === 'yes' ? 'badge-ok' : ''}`; ob.textContent = peer.online === 'yes' ? 'Online' : 'Offline';
                        tdOn.appendChild(ob);
                        const tdAct = document.createElement('td');
                        if (peer.ip) {
                            const tBtn = document.createElement('button');
                            tBtn.type = 'button'; tBtn.className = 'button button-secondary button-small'; tBtn.textContent = 'Test 1433';
                            tBtn.dataset.vpnQuickTestIp = peer.ip;
                            tdAct.appendChild(tBtn);
                        }
                        row.append(tdH, tdIp, tdOs, tdOn, tdAct);
                        peersBody.appendChild(row);
                    });
                }
            }

            // Render OpenVPN table
            const ovpnBody = qs('[data-vpn-ovpn-list]');
            if (ovpnBody) {
                ovpnBody.replaceChildren();
                if (!ovpnProfiles.length) {
                    ovpnBody.innerHTML = '<tr><td colspan="7" class="empty-state">No OpenVPN profiles configured.</td></tr>';
                } else {
                    ovpnProfiles.forEach((p) => {
                        const row = document.createElement('tr');
                        const tdN = document.createElement('td'); tdN.className = 'mono-cell'; tdN.textContent = escapeText(p.unit);
                        const tdSt = document.createElement('td');
                        const sb = document.createElement('span'); sb.className = `badge ${p.state === 'running' ? 'badge-ok' : ''}`; sb.textContent = p.state === 'running' ? 'Running' : 'Stopped';
                        tdSt.appendChild(sb);
                        const tdBoot = document.createElement('td'); tdBoot.textContent = p.autostart === 'yes' ? 'On' : 'Off';
                        const tdRem = document.createElement('td'); tdRem.className = 'mono-cell'; tdRem.textContent = escapeText(p.remote || '—');
                        const tdR = document.createElement('td'); tdR.className = 'mono-cell'; tdR.textContent = escapeText(p.routes || '—');
                        const tdAuth = document.createElement('td'); tdAuth.textContent = p.has_auth === 'yes' ? 'User/Pass' : 'Cert only';
                        const tdAct = document.createElement('td'); tdAct.className = 'sftp-actions';
                        const toggleBtn = document.createElement('button');
                        toggleBtn.type = 'button'; toggleBtn.className = `button ${p.state === 'running' ? 'button-secondary' : 'button-primary'} button-small`;
                        toggleBtn.textContent = p.state === 'running' ? 'Stop' : 'Start';
                        toggleBtn.dataset.vpnAction = p.state === 'running' ? 'vpn-ovpn-down' : 'vpn-ovpn-up';
                        toggleBtn.dataset.vpnTarget = p.name;
                        const bootBtn = document.createElement('button');
                        bootBtn.type = 'button'; bootBtn.className = 'button button-secondary button-small';
                        bootBtn.textContent = p.autostart === 'yes' ? 'Boot Off' : 'Boot On';
                        bootBtn.dataset.vpnAction = 'vpn-ovpn-autostart';
                        bootBtn.dataset.vpnTarget = p.name;
                        bootBtn.dataset.vpnMode = p.autostart === 'yes' ? 'off' : 'on';
                        const delBtn = document.createElement('button');
                        delBtn.type = 'button'; delBtn.className = 'button button-danger button-small'; delBtn.textContent = 'Delete';
                        delBtn.dataset.vpnAction = 'vpn-ovpn-delete'; delBtn.dataset.vpnTarget = p.name;
                        tdAct.append(toggleBtn, bootBtn, delBtn);
                        row.append(tdN, tdSt, tdBoot, tdRem, tdR, tdAuth, tdAct);
                        ovpnBody.appendChild(row);
                    });
                }
            }
        } catch (error) { showToast(error.message, true); }
    };

    qs('[data-vpn-refresh]')?.addEventListener('click', loadVpn);

    qsa('[data-vpn-install]').forEach((btn) => btn.addEventListener('click', async () => {
        const provider = btn.dataset.vpnInstall;
        const confirmRes = await showConfirmModal(`Install ${provider} client package in the background?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const res = await apiPost('vpn-install', provider, true, { current_password: confirmRes.password });
            showToast(res.message || `Installing ${provider}…`);
            if (res.job_id) openJobsSectionAndWatch(res.job_id);
            else await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    }));

    const handleVpnRowAction = async (event) => {
        const btn = event.target.closest('button[data-vpn-action]');
        if (!btn) return;
        const action = btn.dataset.vpnAction;
        const target = btn.dataset.vpnTarget;
        const mode = btn.dataset.vpnMode || '';
        const confirmRes = await showConfirmModal(`Execute ${action} for "${target}"${mode ? ` (${mode})` : ''}?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            const extra = { current_password: confirmRes.password };
            if (mode) extra.mode = mode;
            const res = await apiPost(action, target, true, extra);
            showToast(res.output || 'VPN updated.');
            await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    };
    qs('[data-vpn-wg-list]')?.addEventListener('click', handleVpnRowAction);
    qs('[data-vpn-ovpn-list]')?.addEventListener('click', handleVpnRowAction);

    qs('[data-vpn-wg-file]')?.addEventListener('change', async (event) => {
        const file = event.target.files?.[0];
        if (!file) return;
        if (file.size > 65536) { showToast('WireGuard file exceeds 64 KB limit.', true); event.target.value = ''; return; }
        const text = await file.text();
        if (qs('[data-vpn-wg-config]')) qs('[data-vpn-wg-config]').value = text;
        const nameInput = qs('[data-vpn-wg-name]');
        if (nameInput && !nameInput.value.trim()) {
            const base = file.name.replace(/\.[^.]+$/, '').toLowerCase().replace(/^wg-/, '').replace(/[^a-z0-9_-]/g, '').slice(0, 11);
            if (base && /^[a-z0-9]/.test(base)) nameInput.value = base;
        }
        showToast(`Loaded ${file.name}. Verify AllowedIPs before saving.`);
    });

    qs('[data-vpn-wg-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const name = (qs('[data-vpn-wg-name]')?.value || '').trim().toLowerCase();
        const cfg = qs('[data-vpn-wg-config]')?.value || '';
        if (!name || !cfg.trim()) { showToast('Profile name and WireGuard config are required.', true); return; }
        const confirmRes = await showConfirmModal(`Save WireGuard profile "wg-${name}"?`, true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('vpn-wg-save', name, true, { vpn_config: cfg, current_password: confirmRes.password });
            showToast(`WireGuard profile wg-${name} saved.`);
            event.target.reset();
            await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-vpn-ts-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const authKey = (qs('[data-vpn-ts-key]')?.value || '').trim();
        const hostname = (qs('[data-vpn-ts-hostname]')?.value || '').trim().toLowerCase();
        const acceptRoutes = qs('[data-vpn-ts-accept-routes]')?.checked ? 'yes' : 'no';
        const confirmRes = await showConfirmModal('Connect Tailscale with these settings?', true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('vpn-ts-up', '', true, { auth_key: authKey, hostname, accept_routes: acceptRoutes, current_password: confirmRes.password });
            showToast('Tailscale connected.');
            if (qs('[data-vpn-ts-key]')) qs('[data-vpn-ts-key]').value = '';
            await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qsa('[data-vpn-ts-action]').forEach((btn) => btn.addEventListener('click', async () => {
        const action = btn.dataset.vpnTsAction;
        const label = action === 'vpn-ts-logout' ? 'Logout this server from Tailscale?' : 'Disconnect Tailscale tunnel?';
        const confirmRes = await showConfirmModal(label, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost(action, '', true, { current_password: confirmRes.password });
            showToast('Tailscale updated.');
            await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    }));

    qs('[data-vpn-ts-peers]')?.addEventListener('click', (event) => {
        const btn = event.target.closest('button[data-vpn-quick-test-ip]');
        if (!btn) return;
        if (qs('[data-vpn-test-host]')) qs('[data-vpn-test-host]').value = btn.dataset.vpnQuickTestIp;
        if (qs('[data-vpn-test-port]')) qs('[data-vpn-test-port]').value = '1433';
        qs('[data-vpn-test-form]')?.requestSubmit();
    });

    qs('[data-vpn-ovpn-file]')?.addEventListener('change', async (event) => {
        const file = event.target.files?.[0];
        if (!file) return;
        if (file.size > 131072) { showToast('OpenVPN file exceeds 128 KB limit.', true); event.target.value = ''; return; }
        const text = await file.text();
        if (qs('[data-vpn-ovpn-config]')) qs('[data-vpn-ovpn-config]').value = text;
        const nameInput = qs('[data-vpn-ovpn-name]');
        if (nameInput && !nameInput.value.trim()) {
            const base = file.name.replace(/\.[^.]+$/, '').toLowerCase().replace(/^sc-/, '').replace(/[^a-z0-9_-]/g, '').slice(0, 21);
            if (base && /^[a-z0-9]/.test(base)) nameInput.value = base;
        }
        if (/^\s*auth-user-pass\b/m.test(text)) {
            showToast(`Loaded ${file.name} — detected auth-user-pass (enter VPN Username & Password if required).`);
        } else {
            showToast(`Loaded ${file.name}. Enter Split-Tunnel Subnets before saving.`);
        }
    });

    qs('[data-vpn-ovpn-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const name = (qs('[data-vpn-ovpn-name]')?.value || '').trim().toLowerCase();
        const routes = (qs('[data-vpn-ovpn-routes]')?.value || '').trim();
        const vpnUser = (qs('[data-vpn-ovpn-user]')?.value || '').trim();
        const vpnPass = qs('[data-vpn-ovpn-pass]')?.value || '';
        const cfg = qs('[data-vpn-ovpn-config]')?.value || '';
        if (!name || !routes || !cfg.trim()) { showToast('Profile name, split-tunnel routes, and .ovpn config are required.', true); return; }
        const confirmRes = await showConfirmModal(`Save OpenVPN profile "sc-${name}" with split-tunnel routes (${routes})?`, true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('vpn-ovpn-save', name, true, {
                vpn_routes: routes, vpn_username: vpnUser, vpn_password: vpnPass, vpn_config: cfg,
                current_password: confirmRes.password,
            });
            showToast(`OpenVPN profile sc-${name} saved.`);
            event.target.reset();
            await loadVpn();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qsa('[data-vpn-port-preset]').forEach((btn) => btn.addEventListener('click', () => {
        if (qs('[data-vpn-test-port]')) qs('[data-vpn-test-port]').value = btn.dataset.vpnPortPreset;
    }));

    qs('[data-vpn-test-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const host = (qs('[data-vpn-test-host]')?.value || '').trim();
        const port = (qs('[data-vpn-test-port]')?.value || '').trim();
        const badge = qs('[data-vpn-test-result]');
        if (!host || !port) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        if (badge) { badge.className = 'badge badge-info'; badge.textContent = `Testing ${host}:${port}…`; }
        try {
            const res = await apiPost('vpn-test', '', false, { host, port });
            if (badge) { badge.className = 'badge badge-ok'; badge.textContent = res.output || `REACHABLE ${host}:${port}`; }
            showToast(res.output || `Connected to ${host}:${port}`);
        } catch (error) {
            if (badge) { badge.className = 'badge badge-bad'; badge.textContent = error.message; }
            showToast(error.message, true);
        } finally { if (btn) btn.disabled = false; }
    });

    // --- VPN Server (Private Network Only) ---
    const vpnProfileModal = qs('[data-vpn-profile-modal]');
    const closeVpnProfileModal = () => {
        if (!vpnProfileModal) return;
        vpnProfileModal.hidden = true;
        vpnProfileModal.setAttribute('aria-hidden', 'true');
        lastVpnProfile = { text: '', filename: 'vpn-client.conf' };
        body.classList.remove('modal-open');
    };
    const showVpnProfileModal = (title, configText, filename, qrSvg = '') => {
        if (!vpnProfileModal || !configText) return;
        lastVpnProfile = { text: configText, filename: filename || 'vpn-client.conf' };
        setText('[data-vpn-profile-title]', title);
        if (qs('[data-vpn-profile-text]')) qs('[data-vpn-profile-text]').value = configText;
        const dlBtn = qs('[data-vpn-profile-download]');
        if (dlBtn) dlBtn.textContent = `Download ${lastVpnProfile.filename}`;
        const qrWrap = qs('[data-vpn-profile-qr-wrap]');
        const qrImg = qs('[data-vpn-profile-qr]');
        if (qrWrap && qrImg) {
            if (qrSvg) { qrImg.src = qrSvg; qrWrap.hidden = false; }
            else { qrImg.removeAttribute('src'); qrWrap.hidden = true; }
        }
        vpnProfileModal.hidden = false;
        vpnProfileModal.setAttribute('aria-hidden', 'false');
        body.classList.add('modal-open');
    };
    qs('[data-vpn-profile-close]')?.addEventListener('click', closeVpnProfileModal);
    vpnProfileModal?.addEventListener('click', (event) => { if (event.target === vpnProfileModal) closeVpnProfileModal(); });
    qs('[data-vpn-profile-copy]')?.addEventListener('click', async () => {
        if (!lastVpnProfile.text) return;
        try { await navigator.clipboard.writeText(lastVpnProfile.text); showToast('VPN client config copied.'); }
        catch { showToast('Unable to copy automatically; please select and copy manually.', true); }
    });
    qs('[data-vpn-profile-download]')?.addEventListener('click', () => {
        if (!lastVpnProfile.text) return;
        const blob = new Blob([lastVpnProfile.text], { type: 'text/plain;charset=utf-8' });
        const url = URL.createObjectURL(blob);
        const link = document.createElement('a');
        link.href = url;
        link.download = lastVpnProfile.filename;
        document.body.appendChild(link);
        link.click();
        link.remove();
        window.setTimeout(() => URL.revokeObjectURL(url), 1000);
        showToast(`Downloaded ${lastVpnProfile.filename}`);
    });

    const switchVpnSrvTab = (tab) => {
        qsa('[data-vpnsrv-tab]').forEach((btn) => {
            const active = btn.dataset.vpnsrvTab === tab;
            btn.classList.toggle('button-primary', active);
            btn.classList.toggle('button-ghost', !active);
        });
        qsa('[data-vpnsrv-tab-panel]').forEach((panel) => {
            panel.hidden = panel.dataset.vpnsrvTabPanel !== tab;
        });
    };
    qsa('[data-vpnsrv-tab]').forEach((btn) => btn.addEventListener('click', () => switchVpnSrvTab(btn.dataset.vpnsrvTab)));

    const renderVpnSrvCard = (provider, installed, running, metaText) => {
        const badge = qs(`[data-vpnsrv-badge="${provider}"]`);
        if (badge) {
            badge.className = `badge ${installed ? (running ? 'badge-ok' : 'badge-info') : ''}`;
            badge.textContent = installed ? (running ? 'Running' : 'Installed') : 'Not installed';
        }
        const stat = qs(`[data-vpnsrv-stat="${provider}"]`);
        if (stat) stat.textContent = installed ? (running ? 'Running' : 'Stopped') : 'Not installed';
        const meta = qs(`[data-vpnsrv-meta="${provider}"]`);
        if (meta && metaText) meta.textContent = metaText;
        const wrap = qs(`[data-vpnsrv-install-wrap="${provider}"]`);
        if (wrap) wrap.hidden = installed;
    };

    const loadVpnServer = async () => {
        try {
            const res = await apiGet('vpn-server');
            const d = res.data || {};
            vpnSrvCache = d;
            const wg = d.wireguard || {};
            const ts = d.tailscale || {};
            const tsRt = ts.runtime || {};
            const ovpn = d.openvpn || {};
            const detectedHost = d.detected_host || '';
            qsa('[data-vpnsrv-detected-note]').forEach((el) => {
                el.textContent = detectedHost
                    ? `Auto-detected endpoint: ${detectedHost} (editable — if using a Cloudflare domain, set DNS Only)`
                    : 'Enter this server’s Public IP or DNS-only domain.';
            });

            const wgRunning = wg.state === 'running';
            renderVpnSrvCard('wireguard', wg.installed === 'yes', wgRunning,
                wg.configured === 'yes' ? `${wg.subnet} · UDP ${wg.port} · ${(wg.peers || []).length} peers` : 'Not configured yet');

            const tsRunning = ts.state === 'running';
            renderVpnSrvCard('tailscale', ts.installed === 'yes', tsRunning,
                tsRt.ip ? `IP: ${tsRt.ip}${ts.advertise_routes ? ` · Routes: ${ts.advertise_routes}` : ''}` : 'Private mesh hub (no exit node)');

            const ovpnRunning = ovpn.state === 'running';
            renderVpnSrvCard('openvpn', ovpn.installed === 'yes', ovpnRunning,
                ovpn.configured === 'yes' ? `${ovpn.subnet} · ${String(ovpn.proto || 'udp').toUpperCase()} ${ovpn.port} · ${(ovpn.clients || []).length} clients` : 'Not configured yet');

            // WireGuard Server section
            setText('[data-vpnsrv-wg="state"]', wgRunning ? 'Running' : 'Stopped');
            setText('[data-vpnsrv-wg="autostart"]', wg.autostart === 'yes' ? 'Enabled' : 'Disabled');
            setText('[data-vpnsrv-wg="server_ip"]', wg.server_ip || '—');
            setText('[data-vpnsrv-wg="public_key"]', wg.public_key || '—');
            const wgHostInput = qs('[data-vpnsrv-wg-host]');
            if (wgHostInput && !wgHostInput.value) wgHostInput.value = wg.public_host || detectedHost;
            if (wg.port && qs('[data-vpnsrv-wg-port]')) qs('[data-vpnsrv-wg-port]').value = String(wg.port);
            if (wg.subnet && qs('[data-vpnsrv-wg-subnet]')) qs('[data-vpnsrv-wg-subnet]').value = wg.subnet;
            const wgToggle = qs('[data-vpnsrv-wg-toggle]');
            if (wgToggle) {
                wgToggle.textContent = wgRunning ? 'Stop Server' : 'Start Server';
                wgToggle.className = `button ${wgRunning ? 'button-danger' : 'button-secondary'}`;
            }
            const wgBoot = qs('[data-vpnsrv-wg-boot]');
            if (wgBoot) wgBoot.textContent = wg.autostart === 'yes' ? 'Boot Off' : 'Boot On';

            const wgPeersBody = qs('[data-vpnsrv-wg-peers]');
            if (wgPeersBody) {
                const peers = Array.isArray(wg.peers) ? wg.peers : [];
                wgPeersBody.replaceChildren();
                if (!peers.length) {
                    wgPeersBody.innerHTML = '<tr><td colspan="6" class="empty-state">No WireGuard peers configured.</td></tr>';
                } else {
                    peers.forEach((p) => {
                        const row = document.createElement('tr');
                        const tdN = document.createElement('td'); tdN.textContent = escapeText(p.name);
                        const tdIp = document.createElement('td'); tdIp.className = 'mono-cell'; tdIp.textContent = escapeText(p.ip);
                        const tdPk = document.createElement('td'); tdPk.className = 'mono-cell'; tdPk.textContent = escapeText(p.public_key ? `${p.public_key.slice(0, 18)}…` : '—');
                        const tdSub = document.createElement('td'); tdSub.className = 'mono-cell'; tdSub.textContent = escapeText(p.client_subnets || '—');
                        const tdCr = document.createElement('td'); tdCr.textContent = escapeText(p.created_at || '—');
                        const tdAct = document.createElement('td');
                        const rm = document.createElement('button');
                        rm.type = 'button'; rm.className = 'button button-danger button-small'; rm.textContent = 'Revoke';
                        rm.dataset.vpnsrvWgPeerRemove = p.name;
                        tdAct.appendChild(rm);
                        row.append(tdN, tdIp, tdPk, tdSub, tdCr, tdAct);
                        wgPeersBody.appendChild(row);
                    });
                }
            }

            // Tailscale Hub section
            setText('[data-vpnsrv-ts="state"]', tsRunning ? 'Running (Private Hub)' : (tsRt.state || 'Stopped'));
            setText('[data-vpnsrv-ts="ip"]', tsRt.ip || '—');
            setText('[data-vpnsrv-ts="hostname"]', ts.hostname || tsRt.hostname || '—');
            setText('[data-vpnsrv-ts="routes"]', ts.advertise_routes || 'Mesh only (no advertised subnets)');
            if (ts.hostname && qs('[data-vpnsrv-ts-hostname]') && !qs('[data-vpnsrv-ts-hostname]').value) qs('[data-vpnsrv-ts-hostname]').value = ts.hostname;
            if (ts.advertise_routes && qs('[data-vpnsrv-ts-routes]') && !qs('[data-vpnsrv-ts-routes]').value) qs('[data-vpnsrv-ts-routes]').value = ts.advertise_routes;

            const tsPeersBody = qs('[data-vpnsrv-ts-peers]');
            if (tsPeersBody) {
                const peers = Array.isArray(tsRt.peers) ? tsRt.peers : [];
                tsPeersBody.replaceChildren();
                if (!peers.length) {
                    tsPeersBody.innerHTML = '<tr><td colspan="4" class="empty-state">No Tailscale peers detected.</td></tr>';
                } else {
                    peers.forEach((peer) => {
                        const row = document.createElement('tr');
                        const tdH = document.createElement('td'); tdH.textContent = escapeText(peer.hostname || peer.dns_name || '—');
                        const tdIp = document.createElement('td'); tdIp.className = 'mono-cell'; tdIp.textContent = escapeText(peer.ip || '—');
                        const tdOs = document.createElement('td'); tdOs.textContent = escapeText(peer.os || '—');
                        const tdOn = document.createElement('td');
                        const ob = document.createElement('span'); ob.className = `badge ${peer.online === 'yes' ? 'badge-ok' : ''}`; ob.textContent = peer.online === 'yes' ? 'Online' : 'Offline';
                        tdOn.appendChild(ob);
                        row.append(tdH, tdIp, tdOs, tdOn);
                        tsPeersBody.appendChild(row);
                    });
                }
            }

            // OpenVPN Server section
            setText('[data-vpnsrv-ovpn="state"]', ovpnRunning ? 'Running' : 'Stopped');
            setText('[data-vpnsrv-ovpn="autostart"]', ovpn.autostart === 'yes' ? 'Enabled' : 'Disabled');
            setText('[data-vpnsrv-ovpn="subnet"]', ovpn.subnet || '—');
            setText('[data-vpnsrv-ovpn="endpoint"]', ovpn.public_host ? `${ovpn.public_host}:${ovpn.port} (${String(ovpn.proto || 'udp').toUpperCase()})` : '—');
            const ovpnHostInput = qs('[data-vpnsrv-ovpn-host]');
            if (ovpnHostInput && !ovpnHostInput.value) ovpnHostInput.value = ovpn.public_host || detectedHost;
            if (ovpn.port && qs('[data-vpnsrv-ovpn-port]')) qs('[data-vpnsrv-ovpn-port]').value = String(ovpn.port);
            if (ovpn.proto && qs('[data-vpnsrv-ovpn-proto]')) qs('[data-vpnsrv-ovpn-proto]').value = ovpn.proto;
            if (ovpn.subnet && qs('[data-vpnsrv-ovpn-subnet]')) qs('[data-vpnsrv-ovpn-subnet]').value = ovpn.subnet;
            const ovpnToggle = qs('[data-vpnsrv-ovpn-toggle]');
            if (ovpnToggle) {
                ovpnToggle.textContent = ovpnRunning ? 'Stop Server' : 'Start Server';
                ovpnToggle.className = `button ${ovpnRunning ? 'button-danger' : 'button-secondary'}`;
            }
            const ovpnBoot = qs('[data-vpnsrv-ovpn-boot]');
            if (ovpnBoot) ovpnBoot.textContent = ovpn.autostart === 'yes' ? 'Boot Off' : 'Boot On';

            const ovpnClientsBody = qs('[data-vpnsrv-ovpn-clients]');
            if (ovpnClientsBody) {
                const clients = Array.isArray(ovpn.clients) ? ovpn.clients : [];
                ovpnClientsBody.replaceChildren();
                if (!clients.length) {
                    ovpnClientsBody.innerHTML = '<tr><td colspan="4" class="empty-state">No OpenVPN clients issued.</td></tr>';
                } else {
                    clients.forEach((c) => {
                        const row = document.createElement('tr');
                        const tdN = document.createElement('td'); tdN.textContent = escapeText(c.name);
                        const tdS = document.createElement('td'); tdS.className = 'mono-cell'; tdS.textContent = escapeText(c.serial || '—');
                        const tdCr = document.createElement('td'); tdCr.textContent = escapeText(c.created_at || '—');
                        const tdAct = document.createElement('td');
                        const rm = document.createElement('button');
                        rm.type = 'button'; rm.className = 'button button-danger button-small'; rm.textContent = 'Revoke';
                        rm.dataset.vpnsrvOvpnClientRevoke = c.name;
                        tdAct.appendChild(rm);
                        row.append(tdN, tdS, tdCr, tdAct);
                        ovpnClientsBody.appendChild(row);
                    });
                }
            }
        } catch (error) { showToast(error.message, true); }
    };

    qs('[data-vpnsrv-refresh]')?.addEventListener('click', loadVpnServer);
    qsa('[data-vpnsrv-fill-host]').forEach((btn) => btn.addEventListener('click', () => {
        const targetInput = qs(btn.dataset.vpnsrvFillHost);
        const host = vpnSrvCache?.detected_host || '';
        if (!targetInput) return;
        if (!host) { showToast('No public IP or domain detected automatically.', true); return; }
        targetInput.value = host;
        showToast(`Filled detected endpoint: ${host}`);
    }));

    qs('[data-vpnsrv-wg-config-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const host = (qs('[data-vpnsrv-wg-host]')?.value || '').trim();
        const port = (qs('[data-vpnsrv-wg-port]')?.value || '').trim();
        const subnet = (qs('[data-vpnsrv-wg-subnet]')?.value || '').trim();
        const confirmRes = await showConfirmModal(`Save WireGuard VPN Server settings (${host}:${port}, subnet ${subnet})?`, true);
        if (!confirmRes.ok) return;
        try {
            await apiPost('vpn-srv-wg-configure', '', true, { host, port, subnet, current_password: confirmRes.password });
            showToast('WireGuard VPN Server configured.');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
    });

    qs('[data-vpnsrv-wg-toggle]')?.addEventListener('click', async (event) => {
        const isRunning = vpnSrvCache?.wireguard?.state === 'running';
        const action = isRunning ? 'vpn-srv-wg-stop' : 'vpn-srv-wg-start';
        const msg = isRunning
            ? 'Stop WireGuard VPN Server?'
            : 'Start WireGuard VPN Server (Private Network only)? Active VPN Clients will be automatically stopped and disabled.';
        const confirmRes = await showConfirmModal(msg, true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget; btn.disabled = true;
        try {
            const res = await apiPost(action, '', true, { current_password: confirmRes.password });
            showToast(res.output || 'WireGuard VPN Server updated.');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-wg-boot]')?.addEventListener('click', async (event) => {
        const nextMode = vpnSrvCache?.wireguard?.autostart === 'yes' ? 'off' : 'on';
        const confirmRes = await showConfirmModal(`Set WireGuard VPN Server boot autostart to ${nextMode}?`, true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget; btn.disabled = true;
        try {
            await apiPost('vpn-srv-wg-autostart', '', true, { mode: nextMode, current_password: confirmRes.password });
            showToast(`WireGuard Server autostart: ${nextMode}.`);
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-wg-peer-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const name = (qs('[data-vpnsrv-wg-peer-name]')?.value || '').trim().toLowerCase();
        const clientSubnets = (qs('[data-vpnsrv-wg-peer-subnets]')?.value || '').trim();
        if (!name) return;
        const confirmRes = await showConfirmModal(`Create WireGuard peer "${name}"?`, true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            const res = await apiPost('vpn-srv-wg-peer-add', name, true, { client_subnets: clientSubnets, current_password: confirmRes.password });
            showToast(`WireGuard peer ${name} created.`);
            event.target.reset();
            if (res.client_config) showVpnProfileModal(`WireGuard Client Profile — ${name}`, res.client_config, res.client_filename, res.qr_svg || '');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-vpnsrv-wg-peers]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-vpnsrv-wg-peer-remove]');
        if (!btn) return;
        const name = btn.dataset.vpnsrvWgPeerRemove;
        const confirmRes = await showConfirmModal(`Revoke and delete WireGuard peer "${name}"?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost('vpn-srv-wg-peer-remove', name, true, { current_password: confirmRes.password });
            showToast(`Peer ${name} revoked.`);
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-ts-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const authKey = (qs('[data-vpnsrv-ts-key]')?.value || '').trim();
        const hostname = (qs('[data-vpnsrv-ts-hostname]')?.value || '').trim().toLowerCase();
        const routes = (qs('[data-vpnsrv-ts-routes]')?.value || '').trim();
        const confirmRes = await showConfirmModal('Start Tailscale Private Hub (no exit node)? Active WireGuard & OpenVPN Clients will be automatically stopped and disabled.', true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            await apiPost('vpn-srv-ts-start', '', true, { auth_key: authKey, hostname, vpn_routes: routes, current_password: confirmRes.password });
            showToast('Tailscale Private Hub started.');
            if (qs('[data-vpnsrv-ts-key]')) qs('[data-vpnsrv-ts-key]').value = '';
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-vpnsrv-ts-stop]')?.addEventListener('click', async (event) => {
        const confirmRes = await showConfirmModal('Stop Tailscale Private Hub?', true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget; btn.disabled = true;
        try {
            await apiPost('vpn-srv-ts-stop', '', true, { current_password: confirmRes.password });
            showToast('Tailscale Private Hub stopped.');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-ovpn-config-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const host = (qs('[data-vpnsrv-ovpn-host]')?.value || '').trim();
        const port = (qs('[data-vpnsrv-ovpn-port]')?.value || '').trim();
        const protocol = qs('[data-vpnsrv-ovpn-proto]')?.value || 'udp';
        const subnet = (qs('[data-vpnsrv-ovpn-subnet]')?.value || '').trim();
        const confirmRes = await showConfirmModal(`Configure OpenVPN Server (${host}:${port}/${protocol}, subnet ${subnet}) and initialize PKI?`, true);
        if (!confirmRes.ok) return;
        try {
            await apiPost('vpn-srv-ovpn-configure', '', true, { host, port, protocol, subnet, current_password: confirmRes.password });
            showToast('OpenVPN Server configured.');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
    });

    qs('[data-vpnsrv-ovpn-toggle]')?.addEventListener('click', async (event) => {
        const isRunning = vpnSrvCache?.openvpn?.state === 'running';
        const action = isRunning ? 'vpn-srv-ovpn-stop' : 'vpn-srv-ovpn-start';
        const msg = isRunning
            ? 'Stop OpenVPN Server?'
            : 'Start OpenVPN Server (Private Network only)? Active VPN Clients will be automatically stopped and disabled.';
        const confirmRes = await showConfirmModal(msg, true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget; btn.disabled = true;
        try {
            const res = await apiPost(action, '', true, { current_password: confirmRes.password });
            showToast(res.output || 'OpenVPN Server updated.');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-ovpn-boot]')?.addEventListener('click', async (event) => {
        const nextMode = vpnSrvCache?.openvpn?.autostart === 'yes' ? 'off' : 'on';
        const confirmRes = await showConfirmModal(`Set OpenVPN Server boot autostart to ${nextMode}?`, true);
        if (!confirmRes.ok) return;
        const btn = event.currentTarget; btn.disabled = true;
        try {
            await apiPost('vpn-srv-ovpn-autostart', '', true, { mode: nextMode, current_password: confirmRes.password });
            showToast(`OpenVPN Server autostart: ${nextMode}.`);
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    qs('[data-vpnsrv-ovpn-client-form]')?.addEventListener('submit', async (event) => {
        event.preventDefault();
        const name = (qs('[data-vpnsrv-ovpn-client-name]')?.value || '').trim().toLowerCase();
        if (!name) return;
        const confirmRes = await showConfirmModal(`Issue OpenVPN client certificate and inline .ovpn profile for "${name}"?`, true);
        if (!confirmRes.ok) return;
        const btn = event.target.querySelector('button[type="submit"]');
        if (btn) btn.disabled = true;
        try {
            const res = await apiPost('vpn-srv-ovpn-client-add', name, true, { current_password: confirmRes.password });
            showToast(`OpenVPN client ${name} issued.`);
            event.target.reset();
            if (res.client_config) showVpnProfileModal(`OpenVPN Client Profile — ${name}`, res.client_config, res.client_filename, '');
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { if (btn) btn.disabled = false; }
    });

    qs('[data-vpnsrv-ovpn-clients]')?.addEventListener('click', async (event) => {
        const btn = event.target.closest('button[data-vpnsrv-ovpn-client-revoke]');
        if (!btn) return;
        const name = btn.dataset.vpnsrvOvpnClientRevoke;
        const confirmRes = await showConfirmModal(`Revoke OpenVPN client certificate "${name}" and update CRL?`, true);
        if (!confirmRes.ok) return;
        btn.disabled = true;
        try {
            await apiPost('vpn-srv-ovpn-client-revoke', name, true, { current_password: confirmRes.password });
            showToast(`OpenVPN client ${name} revoked.`);
            await loadVpnServer();
        } catch (error) { showToast(error.message, true); }
        finally { btn.disabled = false; }
    });

    // --- Navigation & Generic Action Buttons ---
    const sectionTitles = {
        dashboard: 'Dashboard Overview', websites: 'Websites', nginx: 'Nginx', 'php-fpm': 'PHP-FPM',
        extensions: 'Extensions',
        mariadb: 'MariaDB', sftp: 'SFTP Users', ssl: 'SSL Certificates', firewall: 'Firewall', vpn: 'VPN Clients', 'vpn-server': 'VPN Server',
        'bot-protection': 'Bot Protection', logs: 'Logs', cron: 'Cron Jobs', backup: 'Backup',
        updates: 'System Update', jobs: 'Background Jobs', settings: 'Settings',
    };

    const navigateTo = (section) => {
        qsa('[data-section]').forEach((item) => item.classList.toggle('is-active', item.dataset.section === section));
        qsa('[data-panel]').forEach((panel) => panel.classList.toggle('is-visible', panel.dataset.panel === section));
        setText('#page-title', sectionTitles[section] || section);
        qs('#sidebar')?.classList.remove('open');
        if (section === 'websites' || section === 'ssl') loadWebsites();
        if (section === 'nginx') { loadNginxGlobal(); loadNginxFiles(); }
        if (section === 'extensions') loadExtensions();
        if (section === 'mariadb') loadDatabases();
        if (section === 'sftp') loadSftp();
        if (section === 'firewall') loadFirewall();
        if (section === 'vpn') loadVpn();
        if (section === 'vpn-server') loadVpnServer();
        if (section === 'backup') loadBackups();
        if (section === 'cron') loadCron();
        if (section === 'jobs') loadJobs();
    };

    const openJobsSectionAndWatch = (jobId) => {
        navigateTo('jobs');
        watchJob(jobId);
    };

    qsa('[data-section]').forEach((link) => link.addEventListener('click', (event) => {
        event.preventDefault();
        navigateTo(link.dataset.section);
    }));
    qs('[data-info-vpn]')?.addEventListener('click', (event) => {
        event.preventDefault();
        navigateTo(event.currentTarget.dataset.vpnOverviewSection || 'vpn');
    });

    qsa('[data-action]').forEach((button) => button.addEventListener('click', async () => {
        const message = button.dataset.confirm || 'Continue with this administrative action?';
        const needsReauth = button.dataset.reauth === '1';
        const confirmRes = await showConfirmModal(message, needsReauth);
        if (!confirmRes.ok) return;
        button.disabled = true;
        try {
            const extra = needsReauth ? { current_password: confirmRes.password } : {};
            const res = await apiPost(button.dataset.action, '', true, extra);
            showToast(res.message || 'Action completed.');
            if (res.job_id) {
                openJobsSectionAndWatch(res.job_id);
            } else {
                await loadSnapshot();
                if (button.dataset.action === 'firewall-reload') await loadFirewall();
                if (button.dataset.action === 'nginx-backup') await loadNginxFiles();
            }
        } catch (error) { showToast(error.message, true); }
        finally { button.disabled = false; }
    }));

    qs('[data-refresh]')?.addEventListener('click', () => loadSnapshot(false));
    qs('[data-load-logs]')?.addEventListener('click', loadLogs);
    qs('[data-sidebar-toggle]')?.addEventListener('click', () => qs('#sidebar')?.classList.toggle('open'));
    loadSnapshot(false);
    window.setInterval(() => loadSnapshot(true), 30000);
})();
