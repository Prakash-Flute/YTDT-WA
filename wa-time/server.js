const express = require('express');
const {
    default: makeWASocket,
    useMultiFileAuthState,
    DisconnectReason,
    fetchLatestWaWebVersion
} = require('@whiskeysockets/baileys');
const QRCode = require('qrcode');
const path = require('path');

const app = express();
app.use(express.json());

let sock = null;
let qrString = null;
let pairingCode = null;
let waState = 'connecting';

async function startWA() {
    const { state: authState, saveCreds } = await useMultiFileAuthState('baileys_auth');

    // Fetch the latest WhatsApp Web version to avoid 405 / Connection Failure
    let waVersion;
    try {
        const fetched = await fetchLatestWaWebVersion();
        waVersion = Array.isArray(fetched) ? fetched : fetched.version;
        console.log('[WA] Using version:', waVersion.join('.'));
    } catch (err) {
        console.error('[WA] Could not fetch latest version, using fallback:', err.message);
        waVersion = [2, 3000, 1035194821];
    }

    sock = makeWASocket({
        auth: authState,
        version: waVersion,
        printQRInTerminal: false,
        browser: ['Linux', 'Chrome', '22.04.4']
    });

    sock.ev.on('creds.update', saveCreds);
    sock.ev.on('connection.update', async (update) => {
        const { connection, lastDisconnect, qr } = update;
        if (qr) {
            qrString = qr;
            waState = 'qr';
            console.log('[WA] QR generated — open dashboard to scan');
        }
        if (connection === 'open') {
            waState = 'open';
            qrString = null;
            pairingCode = null;
            console.log('[WA] Connected');
        }
        if (connection === 'close') {
            waState = 'close';
            const code = lastDisconnect?.error?.output?.statusCode;
            const shouldReconnect = code !== DisconnectReason.loggedOut;
            console.log('[WA] Disconnected. Code:', code, 'Reconnect:', shouldReconnect);
            if (shouldReconnect) setTimeout(startWA, 4000);
        }
    });
}

// Generate pairing code on demand
app.post('/api/pairing-code', async (req, res) => {
    const { phone } = req.body; // e.g. "919999999999"
    if (!phone) return res.status(400).json({ error: 'Send phone number with country code, no + or spaces. Example: 919999999999' });
    if (!sock) return res.status(503).json({ error: 'Socket not ready' });

    try {
        const code = await sock.requestPairingCode(phone);
        pairingCode = code;
        res.json({ success: true, code: code });
    } catch (err) {
        console.error(err);
        res.status(500).json({ error: err.message || 'Failed to generate pairing code' });
    }
});

app.get('/api/status', async (req, res) => {
    if (waState === 'open') return res.json({ state: 'open' });
    if (waState === 'qr' && qrString) {
        const dataUrl = await QRCode.toDataURL(qrString, { margin: 2, width: 300 });
        return res.json({ state: 'qr', qr: dataUrl, pairingCode: pairingCode });
    }
    res.json({ state: waState, pairingCode: pairingCode });
});

// UPDATED /api/extract — supports normal groups AND channels
app.post('/api/extract', async (req, res) => {
    if (waState !== 'open') {
        return res.status(503).json({
            error: 'WhatsApp not connected.'
        });
    }

    const { inviteCode } = req.body;

    if (!inviteCode || typeof inviteCode !== 'string') {
        return res.status(400).json({
            error: 'Invite link required.'
        });
    }

    try {
        const input = inviteCode.trim();
        let url;

        try {
            url = new URL(
                input.startsWith('http') ? input : 'https://' + input
            );
        } catch {
            return res.status(400).json({
                error: 'Invalid WhatsApp invite link.'
            });
        }

        let creationUnix;
        let name = 'N/A';
        let description = '';
        let subscribers = 0;
        let type = '';

        // ==================================
        // NORMAL WHATSAPP GROUP
        // ==================================
        if (url.hostname === 'chat.whatsapp.com') {
            const code = url.pathname
                .split('/')
                .filter(Boolean)[0];

            if (!code) {
                throw new Error('Invalid group invite link.');
            }

            console.log('[EXTRACT] Checking normal group...');

            const meta = await sock.groupGetInviteInfo(code);

            if (!meta) {
                throw new Error('Group metadata unavailable.');
            }

            creationUnix = Number(meta.creation);
            name = meta.subject || 'N/A';
            type = 'Group';

            console.log('[EXTRACT] Group found:', name);
        }

        // ==================================
        // EXISTING WHATSAPP CHANNEL
        // ==================================
        else if (
            url.hostname === 'whatsapp.com' &&
            url.pathname.startsWith('/channel/')
        ) {
            const code = url.pathname
                .split('/')
                .filter(Boolean)[1];

            if (!code) {
                throw new Error('Invalid channel invite link.');
            }

            console.log('[EXTRACT] Checking channel...');

            const meta = await sock.newsletterMetadata('invite', code);

            if (!meta || !meta.thread_metadata) {
                throw new Error(
                    'Channel not found or metadata unavailable.'
                );
            }

            const tm = meta.thread_metadata;

            creationUnix = Number(tm.creation_time);
            name = tm.name?.text || 'N/A';
            description = tm.description?.text || '';
            subscribers = tm.subscribers_count
                ? parseInt(tm.subscribers_count, 10)
                : 0;

            type = 'Channel';

            console.log('[EXTRACT] Channel found:', name);
        }

        // ==================================
        // UNSUPPORTED LINK
        // ==================================
        else {
            return res.status(400).json({
                error: 'Unsupported link. Use a WhatsApp group or channel invite link.'
            });
        }

        // ==================================
        // TIMESTAMP VALIDATION
        // ==================================
        if (!Number.isFinite(creationUnix) || creationUnix <= 0) {
            throw new Error(
                'Creation timestamp unavailable from WhatsApp.'
            );
        }

        // Convert milliseconds to seconds if needed
        if (creationUnix > 1e12) {
            creationUnix = Math.floor(creationUnix / 1000);
        }

        const createdAt = new Date(creationUnix * 1000);

        if (Number.isNaN(createdAt.getTime())) {
            throw new Error('Invalid creation timestamp.');
        }

        // ==================================
        // RESPONSE
        // ==================================
        res.json({
            success: true,
            type,
            name,
            description,
            subscribers,
            creation: {
                unixSeconds: creationUnix,
                unixMs: creationUnix * 1000,
                utcIso: createdAt.toISOString(),
                utcFormatted: createdAt.toUTCString().replace('GMT', 'UTC')
            }
        });

    } catch (err) {
        console.error('[EXTRACT ERROR]', err);

        res.status(500).json({
            error: err.message || 'Metadata extraction failed.'
        });
    }
});

app.get('/', (req, res) => res.sendFile(path.join(__dirname, 'index.html')));

const PORT = process.env.PORT || 3000;
startWA().then(() => {
    app.listen(PORT, '0.0.0.0', () => {
        console.log(`[Server] http://localhost:${PORT}`);
    });
});