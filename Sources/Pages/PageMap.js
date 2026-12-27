// Runs in a page of today that the app has opened for the browser of an emulated device. That browser gets
// pictures of the page. This says what lies where on them, and does what is asked for there.
(() => {
    if (window.iosQEMU) return;
    const LARGEST = 6000;
    let elements = [];

    const root = () => document.scrollingElement || document.documentElement;
    const clean = text => (text || '').replace(/\s+/g, ' ').trim().slice(0, 200);
    const later = ms => new Promise(done => setTimeout(done, ms));

    const isShown = element => {
        const style = getComputedStyle(element);
        return style.visibility === 'visible' && style.display !== 'none' && +style.opacity > 0.05
            && style.pointerEvents !== 'none';
    };

    // The element at a point of what is on the screen, also in the parts of a page that hide theirs.
    const elementAt = (x, y) => {
        let found = document.elementFromPoint(x, y);
        while (found && found.shadowRoot) {
            const inner = found.shadowRoot.elementFromPoint(x, y);
            if (!inner || inner === found) break;
            found = inner;
        }
        return found;
    };

    const isInside = (inner, outer) => {
        for (let node = inner; node; node = node.parentNode || node.host) if (node === outer) return true;
        return false;
    };

    const all = selector => {
        const found = [];
        const look = where => {
            for (const element of where.querySelectorAll('*')) {
                if (element.matches(selector)) found.push(element);
                if (element.shadowRoot) look(element.shadowRoot);
            }
        };
        look(document);
        return found;
    };

    const color = element => {
        for (let node = element; node; node = node.parentElement || (node.getRootNode() || {}).host) {
            const value = getComputedStyle(node).backgroundColor;
            const parts = (value.match(/[\d.]+/g) || []).map(Number);
            if (parts.length >= 3 && (parts.length < 4 || parts[3] > 0.5)) {
                return '#' + parts.slice(0, 3).map(part => Math.round(part).toString(16).padStart(2, '0')).join('');
            }
        }
        return '#ffffff';
    };

    const textColor = element => {
        const parts = (getComputedStyle(element).color.match(/[\d.]+/g) || [0, 0, 0]).map(Number);
        return '#' + parts.slice(0, 3).map(part => Math.round(part).toString(16).padStart(2, '0')).join('');
    };

    const isText = element => element.matches('textarea, [contenteditable=""], [contenteditable="true"]')
        || (element.matches('input') && /^(text|search|email|url|tel|password|number|)$/.test(element.getAttribute('type') || ''));

    const CLICKABLE = 'a[href], area[href], button, input, select, textarea, summary, label, video, [role=button], '
        + '[role=link], [role=tab], [role=menuitem], [role=option], [role=checkbox], [role=switch], [role=radio], '
        + '[onclick], [contenteditable=""], [contenteditable="true"]';

    // Loads what a page only gets once one sees it, as far as the pictures go.
    const settle = async (limit) => {
        const step = innerHeight || 480, end = Date.now() + limit;
        const start = scrollY;
        for (let y = 0; y < Math.min(root().scrollHeight, LARGEST) && Date.now() < end; y += step) {
            scrollTo(0, y);
            await later(60);
        }
        scrollTo(0, start);
        while (Date.now() < end && [...document.images].some(image => {
            if (image.complete) return false;
            const box = image.getBoundingClientRect();
            return box.width > 1 && box.height > 1 && box.top + scrollY < LARGEST;
        })) await later(80);
        await later(60);
    };

    const describe = () => {
        const start = scrollY, width = root().clientWidth, screen = innerHeight;
        const height = Math.max(screen, Math.min(root().scrollHeight, LARGEST));
        const forms = [], areas = [];
        const candidates = all(CLICKABLE).filter(isShown);
        // What looks as if one can tap it, on pages that say so in no other way.
        for (const element of all('div, span, li, img, svg, td, p, i')) {
            if (areas.length > 3000) break;
            const style = getComputedStyle(element);
            if (style.cursor === 'pointer' && isShown(element) && !element.closest(CLICKABLE)
                && !(element.parentElement && getComputedStyle(element.parentElement).cursor === 'pointer')) {
                candidates.push(element);
            }
        }
        elements = [];
        scrollTo(0, 0);
        const boxes = candidates.map(element => {
            const inline = element.matches('a') && getComputedStyle(element).display === 'inline' && !element.querySelector('img, svg, div, picture, h1, h2, h3');
            let list = inline ? [...element.getClientRects()] : [element.getBoundingClientRect()];
            if (!inline && (list[0].width < 2 || list[0].height < 2)) {
                list = [...element.children].map(child => child.getBoundingClientRect());
            }
            return list.filter(box => box.width > 3 && box.height > 3)
                .map(box => ({ x: box.left, y: box.top + scrollY, w: box.width, h: box.height }));
        });
        // Whether something else lies on it, one screen after the other.
        const visible = boxes.map(list => list.map(() => false));
        for (let top = 0; top < height; top += screen) {
            scrollTo(0, top);
            const at = scrollY;
            if (top) hideFixed(true);
            boxes.forEach((list, index) => list.forEach((box, which) => {
                const y = box.y + box.h / 2 - at;
                if (visible[index][which] || y < 0 || y >= screen) return;
                for (const part of [0.5, 0.15, 0.85]) {
                    const x = box.x + box.w * part;
                    if (x < 0 || x >= width) continue;
                    const there = elementAt(x, y);
                    if (there && (isInside(there, candidates[index]) || isInside(candidates[index], there)
                        || (candidates[index].matches('label') && there.matches('input')))) {
                        visible[index][which] = true;
                        return;
                    }
                }
            }));
        }
        hideFixed(false);
        candidates.forEach((element, index) => {
            const list = boxes[index].filter((_, which) => visible[index][which])
                .map(box => ({
                    x: Math.max(0, Math.round(box.x)), y: Math.max(0, Math.round(box.y)),
                    w: Math.round(Math.min(box.w + Math.min(0, box.x), width - Math.max(0, box.x))), h: Math.round(box.h)
                })).filter(box => box.w > 2 && box.y < height);
            if (!list.length) return;
            const area = { boxes: list, label: clean(element.getAttribute('aria-label') || element.innerText || element.title || element.alt) };
            const link = element.closest('a[href], area[href]');
            const form = element.form || element.closest('form');
            const type = (element.getAttribute('type') || '').toLowerCase();
            if (isText(element)) {
                if (element.disabled || element.readOnly) return;
                const style = getComputedStyle(element);
                Object.assign(area, {
                    kind: type === 'password' ? 'password' : 'text',
                    value: 'value' in element ? element.value : element.innerText,
                    placeholder: clean(element.placeholder || element.getAttribute('aria-label')),
                    size: Math.round(parseFloat(style.fontSize)) || 16, color: textColor(element), background: color(element),
                    left: Math.round(parseFloat(style.paddingLeft)) || 0
                });
            } else if (element.matches('select')) {
                Object.assign(area, {
                    kind: 'select', selected: element.selectedIndex,
                    options: [...element.options].slice(0, 300).map(option => clean(option.text)),
                    size: Math.round(parseFloat(getComputedStyle(element).fontSize)) || 16
                });
            } else if (link && element.matches('a, area') && /^https?:/.test(link.href)
                && (link.href.split('#')[0] !== location.href.split('#')[0] || !link.hash)
                && !/^(#|)$/.test(link.getAttribute('href').trim()) && link.getAttribute('role') !== 'button') {
                Object.assign(area, { kind: 'link', href: link.href });
            } else if (element.matches('label') && !element.control) {
                return;
            } else {
                Object.assign(area, { kind: 'tap' });
            }
            area.id = elements.length;
            elements.push(element);
            if (form) {
                if (!forms.includes(form)) forms.push(form);
                area.form = forms.indexOf(form);
            }
            areas.push(area);
        });
        scrollTo(0, start);
        return {
            title: clean(document.title), url: location.href, width, height, rest: root().scrollHeight > LARGEST,
            background: color(document.body || document.documentElement), areas
        };
    };

    // What stays in place while one scrolls belongs on the first picture only.
    let hidden = [];
    const hideFixed = hide => {
        if (!hide) {
            hidden.forEach(([element, value, priority]) => element.style.setProperty('visibility', value, priority));
            hidden = [];
            return;
        }
        for (const element of all('*')) {
            const position = getComputedStyle(element).position;
            if ((position === 'fixed' || position === 'sticky') && !hidden.some(one => one[0] === element)) {
                hidden.push([element, element.style.getPropertyValue('visibility'), element.style.getPropertyPriority('visibility')]);
                element.style.setProperty('visibility', 'hidden', 'important');
            }
        }
    };

    // Moves to a part of the page for a picture. Returns where that part begins on the screen.
    const show = async (y) => {
        hideFixed(false);
        scrollTo({ left: 0, top: y, behavior: 'instant' });
        if (y > 0) hideFixed(true);
        await later(30);
        const end = Date.now() + 1500;
        while (Date.now() < end && [...document.images].some(image => {
            const box = image.getBoundingClientRect();
            return !image.complete && box.width > 1 && box.bottom > 0 && box.top < innerHeight;
        })) await later(50);
        // Some only stay in place once the page has noticed that it was moved.
        if (y > 0) hideFixed(true);
        return y - scrollY;
    };

    const press = element => {
        element.scrollIntoView({ block: 'center', behavior: 'instant' });
        const box = element.getBoundingClientRect();
        const where = {
            bubbles: true, cancelable: true, composed: true, view: window, button: 0,
            clientX: box.left + box.width / 2, clientY: box.top + box.height / 2
        };
        const pointer = { ...where, pointerId: 1, pointerType: 'touch', isPrimary: true };
        element.dispatchEvent(new PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
        element.dispatchEvent(new MouseEvent('mousedown', where));
        if (element.focus) element.focus({ preventScroll: true });
        element.dispatchEvent(new PointerEvent('pointerup', pointer));
        element.dispatchEvent(new MouseEvent('mouseup', where));
        if (element.click) element.click(); else element.dispatchEvent(new MouseEvent('click', where));
    };

    const type = (element, value) => {
        element.focus({ preventScroll: true });
        if (!('value' in element)) {
            element.textContent = value;
        } else {
            const own = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(element), 'value');
            if (own && own.set) own.set.call(element, value); else element.value = value;
        }
        element.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, data: value, inputType: 'insertText' }));
        element.dispatchEvent(new Event('change', { bubbles: true }));
    };

    const enter = element => {
        const key = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
        const goesOn = element.dispatchEvent(new KeyboardEvent('keydown', key))
            && element.dispatchEvent(new KeyboardEvent('keypress', key));
        element.dispatchEvent(new KeyboardEvent('keyup', key));
        const form = element.form || element.closest('form');
        if (goesOn && form) {
            if (form.requestSubmit) form.requestSubmit(); else form.submit();
        }
    };

    // values: what was typed or chosen, by the number of the area. tapped: the area, -1 for the return key, or -2.
    const act = async (values, tapped) => {
        hideFixed(false);
        let changes = 0, last = null;
        const observer = new MutationObserver(() => { changes = Date.now(); });
        observer.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
        const before = sum();
        let leaves = false;
        const goes = () => { leaves = true; };
        addEventListener('beforeunload', goes);
        for (const [id, value] of Object.entries(values)) {
            const element = elements[id];
            if (!element || !element.isConnected) continue;
            if (element.matches('select')) {
                if (element.selectedIndex === +value) continue;
                element.selectedIndex = +value;
                element.dispatchEvent(new Event('input', { bubbles: true }));
                element.dispatchEvent(new Event('change', { bubbles: true }));
            } else {
                last = element;
                if ((('value' in element) ? element.value : element.innerText) !== value) type(element, value);
            }
        }
        const element = elements[tapped];
        if (element && element.isConnected) press(element);
        else if (tapped === -1 && last) enter(last);
        // Until nothing has changed for a while. If another page comes, this ends with it.
        const start = Date.now();
        await later(350);
        while (Date.now() - start < 4000 && Date.now() - changes < 350) await later(60);
        observer.disconnect();
        // Google thinks about a search for a moment before it goes to the page with what it found.
        const sends = element ? element.type === 'submit' && element.form : tapped === -1 && last;
        const waits = () => {
            const now = sum(), rests = now.at === before.at && !isNews(before.text, now.text, 0.25) && !isNews(before.height, now.height, 0.25);
            return Date.now() - start < (leaves ? 10000 : sends && rests ? 5000 : 0);
        };
        while (waits()) await later(100);
        removeEventListener('beforeunload', goes);
        return Math.round(scrollY);
    };

    // Whether the page has become another one by itself since it was described
    let known = null;
    const sum = () => ({ at: location.href.split('#')[0], text: (document.body || root()).innerText.length, height: root().scrollHeight });
    const isNews = (before, now, share) => Math.abs(now - before) > Math.max(before, now) * share + 40;
    const changed = async (limit) => {
        const end = Date.now() + limit;
        let last = sum();
        while (known && Date.now() < end) {
            await later(700);
            const now = sum();
            // Not before it comes to rest
            const rests = now.text === last.text && now.height === last.height && document.readyState === 'complete';
            last = now;
            if (rests && (now.at !== known.at || isNews(known.text, now.text, 0.25) || isNews(known.height, now.height, 0.25))) return 'yes';
        }
        return known ? 'no' : 'yes';
    };

    window.iosQEMU = { settle, describe: () => { const map = describe(); known = sum(); return map; }, show, act, changed };
})();
