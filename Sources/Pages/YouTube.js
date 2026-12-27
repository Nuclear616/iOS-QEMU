// Finds the videos on a page of YouTube, for YouTube.swift. The website has what it shows in a script on the page.
if (location.hostname.startsWith('consent.')) return 'asks';

const videos = [], shorts = [], seen = new Set();
const text = value => !value ? '' : typeof value === 'string' ? value
    : value.simpleText || value.content || (value.runs || []).map(run => run.text || '').join('');

function add(id, title, author, node, texts) {
    // There is a length on the picture, but not for what is live right now or not there yet.
    const all = JSON.stringify(node);
    const length = text(node.lengthText) || (all.match(/"(?:\d+:)?\d{1,2}:\d\d"/) || [''])[0].replace(/"/g, '');
    if (!title || !length || seen.has(id)) return;
    seen.add(id);
    const channel = (all.match(/"canonicalBaseUrl":"(\/[^"]+)"/) || all.match(/"browseId":"(UC[^"]+)"/) || ['', ''])[1];
    videos.push({
        id, title, author, length, channel: channel.startsWith('UC') ? '/channel/' + channel : channel,
        views: texts.find(one => /\d.* views?$/i.test(one)) || '', age: texts.find(one => / ago$/i.test(one)) || '',
        isShort: false,
    });
}

// These don't have a length.
function addShort(node) {
    const id = node.onTap.innertubeCommand.reelWatchEndpoint.videoId, below = node.belowThumbnailMetadata || {};
    // On the page of a channel, it is only in what VoiceOver says.
    const title = text(node.overlayMetadata.primaryText)
        || (node.accessibilityText || '').replace(/, [\d.,]+ [^,]*views?(, .*)? - play Short$/i, '');
    if (!title || seen.has(id)) return;
    seen.add(id);
    const texts = [node.overlayMetadata, below].flatMap(one =>
        [text(one.secondaryText)].concat(((one.secondRow || {}).metadataParts || []).map(part => text(part.text))));
    const owner = below.avatar?.avatarViewModel?.endpoint?.innertubeCommand?.browseEndpoint || {};
    shorts.push({
        id, title, author: text(below.primaryText).trim(), length: '',
        channel: owner.canonicalBaseUrl || (owner.browseId ? '/channel/' + owner.browseId : ''),
        views: texts.find(one => /\d.* views?$/i.test(one)) || '', age: texts.find(one => / ago$/i.test(one)) || '',
        isShort: true,
    });
}

function look(node) {
    if (!node || typeof node !== 'object') return;
    if (typeof node.videoId === 'string' && (node.title || node.headline) && node.lengthText) {
        // In a playlist, both are in one text.
        const texts = [node.viewCountText, node.shortViewCountText, node.publishedTimeText].map(text)
            .concat(text(node.videoInfo).split(/ [•·] /));
        add(node.videoId, text(node.headline || node.title),
            text(node.ownerText || node.longBylineText || node.shortBylineText), node, texts);
    } else if (node.contentType === 'LOCKUP_CONTENT_TYPE_VIDEO') {
        const about = (node.metadata || {}).lockupMetadataViewModel || {};
        const rows = (((about.metadata || {}).contentMetadataViewModel || {}).metadataRows || [])
            .flatMap(row => row.metadataParts || []).map(part => text(part.text)).filter(Boolean);
        add(node.contentId, text(about.title), rows.find(one => !/( views?| ago)$/i.test(one)) || '', node, rows);
    } else if (node.overlayMetadata && node.onTap?.innertubeCommand?.reelWatchEndpoint) {
        addShort(node);
    } else {
        // Not the advertisements
        for (const key in node) if (!/^(ad[A-Z]|promoted)/.test(key)) look(node[key]);
    }
}

for (const script of document.scripts) {
    const code = script.textContent, start = code.indexOf('ytInitialData =');
    if (start < 0) continue;
    let data = code.slice(start + 15).trim();
    if (data[0] === "'") {
        // It is in a string on the mobile website.
        data = data.slice(1, data.lastIndexOf("'")).replace(/\\(x[0-9a-f]{2}|u[0-9a-f]{4}|[^])/gi, (all, one) =>
            one.length > 1 ? String.fromCharCode(parseInt(one.slice(1), 16)) : { n: '\n', r: '\r', t: '\t' }[one] || one);
    }
    try {
        look(JSON.parse(data.slice(0, data.lastIndexOf('}') + 1)));
    } catch (error) {
        continue;
    }
}
return JSON.stringify(videos.slice(0, 25).concat(shorts.slice(0, 25)));
