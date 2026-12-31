// ---- the interfaces as Web IDL has them (put into dom.js) ----
//
// What an interface's own code does not say for itself: how many
// arguments its constructor and operations take, that they answer for
// an object of it alone (its own names, or all), that its accessors
// have the attribute's name.  Checked against the specifications' IDL by
// tests/charon/grind/idl.js, with no emulator.

if (!INWORKER) {
	// (ops: "name/arguments"; own: whose object is asked; "*" for all)
	const shape = (C, own, ops = '', n = 0) => {
		const P = C.prototype;
		defineProperty(C, 'length', {value: n, configurable: true});
		const mine = (o) => {
			if (o === P || !(o instanceof C))
				throw new TypeError('Illegal invocation');
		};
		const want = new Map(ops.split(' ').filter(Boolean).map((s) => { const [k, l] = s.split('/'); return [k, +l]; }));
		const asked = new Set(own.split(' '));
		for (const k of Object.getOwnPropertyNames(P)) {
			if (k === 'constructor' || k[0] === '_')
				continue;
			const d = Object.getOwnPropertyDescriptor(P, k), all = asked.has('*') || asked.has(k);
			if (!d.configurable)
				continue;
			if (d.get) {
				if (all) {
					const {get, set} = d;
					d.get = getter(k, function () { mine(this); return get.call(this); }).get;
					if (set)
						d.set = setter(k, function (v) { mine(this); set.call(this, v); });
					defineProperty(P, k, d);
				}
			} else if (typeof d.value === 'function') {
				const f = d.value;
				if (all) {
					d.value = {[k](...a) { mine(this); return f.apply(this, a); }}[k];
					defineProperty(d.value, 'length', {value: want.get(k) ?? f.length, configurable: true});
					defineProperty(P, k, d);
				} else if (want.has(k) && f.length !== want.get(k))
					defineProperty(f, 'length', {value: want.get(k), configurable: true});
			}
		}
	};
	shape(Document, 'open close clear captureEvents releaseEvents createCDATASection createAttribute createAttributeNS createEvent createRange createExpression getAnimations', 'createElement/1 createElementNS/2');
	shape(Element, 'getAnimations', 'animate/1 getAnimations/0 getHTML/0');
	shape(ShadowRoot, 'getAnimations activeElement styleSheets', 'getHTML/0');
	shape(NamedNodeMap, 'getNamedItem getNamedItemNS');
	shape(EventTarget, '');
	shape(Node, 'isEqualNode lookupPrefix');
	shape(DOMTokenList, 'length value');
	shape(CustomEvent, '', 'initCustomEvent/1', 1);
	shape(FontFaceSet, 'status');
	shape(CSSStyleSheet, 'replaceSync');
	shape(ValidityState, '*');
	shape(DOMStringList, '');
	shape(UserActivation, '*');
	shape(ToggleEvent, 'oldState newState source', '', 1);
	shape(CommandEvent, 'command source', '', 1);
	shape(FormDataEvent, '', '', 2);
	shape(DataTransfer, 'dropEffect effectAllowed', 'setDragImage/3 clearData/0');
	shape(DataTransferItem, 'getAsString getAsFile');
	shape(DataTransferItemList, '', 'add/1');
	shape(CustomElementRegistry, 'upgrade initialize', 'define/2');
	shape(ElementInternals, '*');
	shape(ImageBitmap, '*');
	shape(ImageBitmapRenderingContext, 'canvas');
	shape(CanvasGradient, 'addColorStop');
	shape(CanvasPattern, 'setTransform', 'setTransform/0');
	shape(Path2D, '', 'addPath/1');
	shape(OffscreenCanvas, 'width height transferToImageBitmap getContext', 'getContext/1 convertToBlob/0', 2);
	for (const C of [CanvasRenderingContext2D, OffscreenCanvasRenderingContext2D])
		shape(C, 'canvas isContextLost globalCompositeOperation imageSmoothingQuality drawFocusIfNeeded getImageData lineCap lineJoin miterLimit textAlign textBaseline direction fontKerning fontStretch fontVariantCaps textRendering',
			'transform/6 createLinearGradient/4 createRadialGradient/6 createConicGradient/3 isPointInPath/2 isPointInStroke/2 drawFocusIfNeeded/1 fillText/3 strokeText/3 drawImage/3 createImageData/1 getImageData/4');
	shape(MessagePort, 'postMessage close onmessage', 'postMessage/1');
	shape(BroadcastChannel, '*', '', 1);
	shape(Worker, 'postMessage terminate', 'postMessage/1', 1);
	shape(SharedWorker, 'port', '', 1);
	shape(TextTrack, 'kind label language id mode activeCues cues');
	shape(TextTrackCue, '*');
	shape(TextTrackCueList, 'length getCueById');
	shape(TextTrackList, '');
	shape(TimeRanges, '');
	shape(MediaError, '');
	shape(History, '*', 'pushState/2 replaceState/2');
	shape(HTMLSelectElement, 'type item namedItem', 'add/1 remove/0');
	shape(HTMLOptionsCollection, 'length', 'add/1');
	shape(HTMLFormControlsCollection, 'namedItem');
	shape(RadioNodeList, 'value');
	shape(HTMLInputElement, 'files selectionStart selectionEnd selectionDirection setSelectionRange setRangeText', 'setSelectionRange/2 setRangeText/1');
	shape(HTMLTextAreaElement, 'setSelectionRange setRangeText', 'setSelectionRange/2 setRangeText/1');
	shape(HTMLFormElement, '', 'requestSubmit/0');
	shape(G.HTMLDialogElement, 'returnValue requestClose', 'close/0 requestClose/0');
	shape(HTMLCanvasElement, 'getContext toDataURL toBlob', 'getContext/1 toDataURL/0 toBlob/1');
	shape(G.HTMLTableElement, 'tBodies rows');
	shape(G.HTMLTableSectionElement, 'rows');
	shape(G.HTMLTableRowElement, 'cells');
	shape(HTMLTrackElement, 'readyState track');
	shape(G.HTMLTitleElement, 'text');
	shape(HTMLAnchorElement, 'text');
	shape(HTMLOptionElement, 'text');
	shape(G.HTMLOutputElement, 'defaultValue');
	shape(G.HTMLMarqueeElement, 'start stop');
	shape(HTMLVideoElement, 'videoWidth videoHeight');
	shape(G.HTMLProgressElement, 'max');
	shape(External, '*');
	shape(ImageData, '', '', 2);
	shape(HTMLMediaElement, 'srcObject canPlayType pause getStartDate', 'canPlayType/1');
	// (an accessor put in with none has its attribute's name)
	for (const C of [Element, HTMLElement, MathMLElement, SVGElement, Location, ...Object.values(HTMLCLASSES)]) {
		const P = C.prototype;
		for (const k of Object.getOwnPropertyNames(P)) {
			const {get, set} = Object.getOwnPropertyDescriptor(P, k);
			if (get && get.name === 'get')
				defineProperty(get, 'name', {value: 'get ' + k, configurable: true});
			if (set && set.name === 'set')
				defineProperty(set, 'name', {value: 'set ' + k, configurable: true});
		}
	}
}
