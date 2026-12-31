import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Mtk from 'gi://Mtk';
import Pango from 'gi://Pango';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const DBUS_NAME = 'org.mozc.CustomLinux.PreeditOverlay';
const DBUS_PATH = '/org/mozc/CustomLinux/PreeditOverlay';

const ANNOTATION_NONE = 0;
const ANNOTATION_UNDERLINE = 1;
const ANNOTATION_HIGHLIGHT = 2;

const VERTICAL_GAP_PX = 8;
const SCREEN_MARGIN_PX = 8;
const FALLBACK_LINE_HEIGHT_PX = 26;
const CARD_STACK_GAP_PX = 6;
const CANDIDATE_RESERVE_HEIGHT_PX = 260;
const SESSION_ANCHOR_RESET_THRESHOLD_PX = 48;

const OverlayInterfaceXml = `
<node>
  <interface name="org.mozc.CustomLinux.PreeditOverlay">
    <method name="UpdateOverlay">
      <arg name="segments" type="a(si)" direction="in"/>
      <arg name="cursor_char" type="i" direction="in"/>
      <arg name="candidates" type="a(isss)" direction="in"/>
      <arg name="focused_candidate" type="i" direction="in"/>
      <arg name="aux_text" type="s" direction="in"/>
      <arg name="rect_x" type="i" direction="in"/>
      <arg name="rect_y" type="i" direction="in"/>
      <arg name="rect_w" type="i" direction="in"/>
      <arg name="rect_h" type="i" direction="in"/>
      <arg name="relative" type="b" direction="in"/>
      <arg name="scale" type="d" direction="in"/>
    </method>
    <method name="HidePreedit"/>
    <signal name="CandidateSelected">
      <arg name="id" type="i"/>
    </signal>
  </interface>
</node>
`;

function createLabel(text, styleClass, allowWrap = false) {
    const label = new St.Label({
        text,
        style_class: styleClass,
        y_align: Clutter.ActorAlign.CENTER,
    });
    label.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
    label.clutter_text.line_wrap = allowWrap;
    return label;
}

function computeVerticalPlacement({
    lineTop,
    lineBottom,
    totalH,
    preeditH,
    areaY,
    areaBottom,
    shellScale,
    sessionFlippedAbove,
    sessionAnchorLineTop,
}) {
    const safeScale = (shellScale && shellScale > 0) ? shellScale : 1.0;
    const resetThreshold = Math.round(
        SESSION_ANCHOR_RESET_THRESHOLD_PX * safeScale);

    let nextSessionFlippedAbove = Boolean(sessionFlippedAbove);
    let nextSessionAnchorLineTop = sessionAnchorLineTop;
    if (nextSessionAnchorLineTop === null ||
        nextSessionAnchorLineTop === undefined ||
        Math.abs(lineTop - nextSessionAnchorLineTop) > resetThreshold) {
        nextSessionFlippedAbove = false;
        nextSessionAnchorLineTop = lineTop;
    }

    const reservedTotalH = preeditH +
        Math.round((CARD_STACK_GAP_PX + CANDIDATE_RESERVE_HEIGHT_PX) *
                   safeScale);
    const placementCheckH = Math.max(totalH, reservedTotalH);

    const yBelow = lineBottom + VERTICAL_GAP_PX;
    const yAbove = lineTop - totalH - VERTICAL_GAP_PX;
    const minY = areaY + SCREEN_MARGIN_PX;
    const maxBottom = areaBottom - SCREEN_MARGIN_PX;

    const fitsBelowWithReserve = (yBelow + placementCheckH) <= maxBottom;
    const fitsAboveWithReserve =
        (lineTop - placementCheckH - VERTICAL_GAP_PX) >= minY;
    const fitsActualBelow = (yBelow + totalH) <= maxBottom;
    const fitsActualAbove = yAbove >= minY;

    const spaceBelow = areaBottom - lineBottom;
    const spaceAbove = lineTop - areaY;

    let flippedAbove = false;
    let chosenY;

    if (nextSessionFlippedAbove &&
        (fitsActualAbove || spaceAbove >= spaceBelow)) {
        flippedAbove = true;
        chosenY = Math.max(minY, yAbove);
    } else if (fitsBelowWithReserve) {
        flippedAbove = false;
        chosenY = yBelow;
    } else if (fitsAboveWithReserve) {
        flippedAbove = true;
        chosenY = Math.max(minY, yAbove);
    } else if (fitsActualBelow && !fitsActualAbove) {
        flippedAbove = false;
        chosenY = yBelow;
    } else if (fitsActualAbove && !fitsActualBelow) {
        flippedAbove = true;
        chosenY = yAbove;
    } else if (spaceAbove >= spaceBelow) {
        flippedAbove = true;
        chosenY = Math.max(minY, yAbove);
    } else {
        flippedAbove = false;
        chosenY = Math.max(minY, Math.min(maxBottom - totalH, yBelow));
    }

    nextSessionFlippedAbove = flippedAbove;

    return {
        flippedAbove,
        chosenY,
        sessionFlippedAbove: nextSessionFlippedAbove,
        sessionAnchorLineTop: nextSessionAnchorLineTop,
    };
}

class PreeditOverlayService {
    constructor() {
        this._destroyed = false;
        this._lastState = null;
        this._lastMeasuredW = 0;
        this._lastMeasuredH = 0;
        this._lastMeasuredPreeditH = 0;
        this._sessionFlippedAbove = false;
        this._sessionAnchorLineTop = null;
        this._repositioning = false;

        this._interfaceSettings = new Gio.Settings({
            schema_id: 'org.gnome.desktop.interface',
        });
        this._darkTheme = this._readDarkTheme();
        this._colorSchemeSignalId = this._interfaceSettings.connect(
            'changed::color-scheme', () => {
                this._darkTheme = this._readDarkTheme();
                this._applyCardThemes();
                if (this._lastState) {
                    this._renderAndPosition(this._lastState);
                }
            });

        this._container = new St.BoxLayout({
            vertical: true,
            reactive: false,
            can_focus: false,
            visible: false,
            style_class: 'mozc-overlay-container',
            x_align: Clutter.ActorAlign.START,
        });

        this._preeditCard = new St.BoxLayout({
            vertical: false,
            reactive: false,
            can_focus: false,
            x_align: Clutter.ActorAlign.START,
            x_expand: false,
        });
        this._segmentsBox = new St.BoxLayout({
            vertical: false,
            reactive: false,
            style_class: 'mozc-preedit-segments',
        });
        this._preeditCard.add_child(this._segmentsBox);

        this._candidateCard = new St.BoxLayout({
            vertical: true,
            reactive: true,
            can_focus: false,
            visible: false,
            x_align: Clutter.ActorAlign.START,
            x_expand: false,
        });

        this._container.add_child(this._preeditCard);
        this._container.add_child(this._candidateCard);
        this._cardsFlippedAbove = false;
        this._applyCardThemes();

        Main.layoutManager.addChrome(this._container, {
            affectsStruts: false,
            trackFullscreen: true,
        });

        this._allocSignalId = this._container.connect(
            'notify::allocation', () => {
                if (this._repositioning || this._destroyed ||
                    !this._lastState || !this._container.visible) {
                    return;
                }
                const box = this._container.get_allocation_box();
                const allocW = Math.ceil(box.get_width());
                const allocH = Math.ceil(box.get_height());
                if (allocW > 0 && allocH > 0 &&
                    (Math.abs(allocW - this._lastMeasuredW) > 1 ||
                     Math.abs(allocH - this._lastMeasuredH) > 1)) {
                    const preeditBox = this._preeditCard.get_allocation_box();
                    const allocPreeditH = Math.ceil(preeditBox.get_height());
                    const preeditH = allocPreeditH > 0
                        ? allocPreeditH
                        : (this._lastMeasuredPreeditH || allocH);
                    this._positionWithSize(
                        this._lastState, allocW, allocH, preeditH);
                }
            });

        this._focusWindowSignalId = global.display.connect(
            'notify::focus-window', () => {
                this.HidePreedit();
            });

        this._fcitxWatchId = Gio.bus_watch_name(
            Gio.BusType.SESSION,
            'org.fcitx.Fcitx5',
            Gio.BusNameWatcherFlags.NONE,
            null,
            () => {
                this.HidePreedit();
            });

        this._dbusImpl = Gio.DBusExportedObject.wrapJSObject(
            OverlayInterfaceXml, this);
        this._dbusImpl.export(Gio.DBus.session, DBUS_PATH);
        this._ownerId = Gio.bus_own_name(
            Gio.BusType.SESSION,
            DBUS_NAME,
            Gio.BusNameOwnerFlags.REPLACE |
                Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT,
            null,
            null,
            null);
    }

    _readDarkTheme() {
        try {
            return this._interfaceSettings.get_string('color-scheme') ===
                'prefer-dark';
        } catch (_e) {
            return false;
        }
    }

    _applyCardThemes() {
        const themeClass = this._darkTheme
            ? 'mozc-preedit-card-dark'
            : 'mozc-preedit-card-light';
        if (this._preeditCard) {
            this._preeditCard.style_class = `mozc-preedit-card ${themeClass}`;
        }
        if (this._candidateCard) {
            this._candidateCard.style_class =
                `mozc-candidate-card ${themeClass}`;
        }
    }

    _setCardStackOrder(flippedAbove) {
        if (this._cardsFlippedAbove === flippedAbove) {
            return;
        }
        this._cardsFlippedAbove = flippedAbove;
        this._container.remove_child(this._preeditCard);
        this._container.remove_child(this._candidateCard);
        if (flippedAbove) {
            // Above the cursor line: keep preedit card closest to the inline
            // text and candidate card stacked cleanly above it.
            this._container.add_child(this._candidateCard);
            this._container.add_child(this._preeditCard);
        } else {
            // Below the cursor line: preedit card directly beneath inline text
            // (matching macOS/Windows), candidate card below it.
            this._container.add_child(this._preeditCard);
            this._container.add_child(this._candidateCard);
        }
    }

    UpdateOverlay(segments, cursorChar, candidates, focusedCandidate, auxText,
                  rectX, rectY, rectW, rectH, relative, scale) {
        if (this._destroyed) {
            return;
        }
        if (!segments || segments.length === 0) {
            this.HidePreedit();
            return;
        }

        const state = {
            segments,
            cursorChar,
            candidates: candidates || [],
            focusedCandidate,
            auxText: auxText || '',
            rectX,
            rectY,
            rectW,
            rectH,
            relative,
            scale,
        };
        this._lastState = state;
        this._renderAndPosition(state);
    }

    HidePreedit() {
        this._lastState = null;
        this._lastMeasuredW = 0;
        this._lastMeasuredH = 0;
        this._lastMeasuredPreeditH = 0;
        this._sessionFlippedAbove = false;
        this._sessionAnchorLineTop = null;
        if (this._container) {
            this._container.hide();
        }
    }

    _renderAndPosition(state) {
        this._rebuildSegments(state.segments, state.cursorChar);
        this._rebuildCandidates(
            state.candidates, state.focusedCandidate, state.auxText);
        this._positionContainer(state);
    }

    _rebuildSegments(segments, cursorChar) {
        this._segmentsBox.destroy_all_children();

        const isDark = this._darkTheme;
        const labelClass = `mozc-preedit-label ${
            isDark ? 'mozc-preedit-label-dark' : 'mozc-preedit-label-light'}`;

        let hasHighlight = false;
        for (const [, annotation] of segments) {
            if (annotation === ANNOTATION_HIGHLIGHT) {
                hasHighlight = true;
                break;
            }
        }

        if (!hasHighlight && cursorChar >= 0) {
            this._buildPreConversionView(segments, cursorChar, isDark,
                                         labelClass);
            return;
        }

        for (const [text, annotation] of segments) {
            if (!text) {
                continue;
            }

            const segBox = new St.BoxLayout({
                vertical: true,
                reactive: false,
                style_class: 'mozc-preedit-segment',
            });

            const textBox = new St.Bin({
                reactive: false,
                style_class: annotation === ANNOTATION_HIGHLIGHT
                    ? `mozc-preedit-text-box ${
                        isDark
                            ? 'mozc-preedit-text-box-highlight-dark'
                            : 'mozc-preedit-text-box-highlight-light'}`
                    : 'mozc-preedit-text-box',
                child: createLabel(text, labelClass),
            });
            segBox.add_child(textBox);

            let underlineClass = 'mozc-preedit-underline-none';
            if (annotation === ANNOTATION_HIGHLIGHT) {
                underlineClass = isDark
                    ? 'mozc-preedit-underline-highlight-dark'
                    : 'mozc-preedit-underline-highlight-light';
            } else if (annotation === ANNOTATION_UNDERLINE) {
                underlineClass = isDark
                    ? 'mozc-preedit-underline-normal-dark'
                    : 'mozc-preedit-underline-normal-light';
            }
            const underline = new St.Widget({
                reactive: false,
                x_expand: true,
                style_class: underlineClass,
            });
            segBox.add_child(underline);

            this._segmentsBox.add_child(segBox);
        }
    }

    _buildPreConversionView(segments, cursorChar, isDark, labelClass) {
        let fullText = '';
        let hasUnderline = false;
        for (const [text, annotation] of segments) {
            if (!text) {
                continue;
            }
            fullText += text;
            if (annotation === ANNOTATION_UNDERLINE) {
                hasUnderline = true;
            }
        }

        const chars = Array.from(fullText);
        const clampedPos = Math.max(0, Math.min(cursorChar, chars.length));
        const beforeText = chars.slice(0, clampedPos).join('');
        const afterText = chars.slice(clampedPos).join('');

        const segBox = new St.BoxLayout({
            vertical: true,
            reactive: false,
            style_class: 'mozc-preedit-segment',
        });

        const row = new St.BoxLayout({
            vertical: false,
            reactive: false,
            style_class: 'mozc-preedit-text-box mozc-preedit-caret-row',
        });

        if (beforeText.length > 0) {
            row.add_child(createLabel(beforeText, labelClass));
        }
        const caret = new St.Widget({
            reactive: false,
            y_expand: true,
            style_class: isDark
                ? 'mozc-preedit-caret-dark'
                : 'mozc-preedit-caret-light',
        });
        row.add_child(caret);
        if (afterText.length > 0) {
            row.add_child(createLabel(afterText, labelClass));
        }
        segBox.add_child(row);

        const underline = new St.Widget({
            reactive: false,
            x_expand: true,
            style_class: hasUnderline
                ? (isDark
                    ? 'mozc-preedit-underline-normal-dark'
                    : 'mozc-preedit-underline-normal-light')
                : 'mozc-preedit-underline-none',
        });
        segBox.add_child(underline);

        this._segmentsBox.add_child(segBox);
    }

    _rebuildCandidates(candidates, focusedCandidate, auxText) {
        this._candidateCard.destroy_all_children();

        const hasCandidates = candidates && candidates.length > 0;
        const hasAux = auxText && auxText.length > 0;
        if (!hasCandidates && !hasAux) {
            this._candidateCard.hide();
            return;
        }

        const isDark = this._darkTheme;
        if (hasAux) {
            const auxLabel = createLabel(
                auxText,
                `mozc-candidate-aux ${
                    isDark
                        ? 'mozc-candidate-aux-dark'
                        : 'mozc-candidate-aux-light'}`);
            this._candidateCard.add_child(auxLabel);
        }

        const shortcutClass = `mozc-candidate-shortcut ${
            isDark
                ? 'mozc-candidate-shortcut-dark'
                : 'mozc-candidate-shortcut-light'}`;
        const valueClass = `mozc-candidate-value ${
            isDark ? 'mozc-preedit-label-dark' : 'mozc-preedit-label-light'}`;
        const commentClass = `mozc-candidate-comment ${
            isDark
                ? 'mozc-candidate-comment-dark'
                : 'mozc-candidate-comment-light'}`;

        for (let i = 0; i < candidates.length; i++) {
            const [id, label, value, comment] = candidates[i];
            const isFocused = i === focusedCandidate;
            let rowClass = 'mozc-candidate-row ';
            if (isFocused) {
                rowClass += isDark
                    ? 'mozc-candidate-row-focused-dark'
                    : 'mozc-candidate-row-focused-light';
            } else {
                rowClass += isDark
                    ? 'mozc-candidate-row-hover-dark'
                    : 'mozc-candidate-row-hover-light';
            }

            const row = new St.BoxLayout({
                vertical: false,
                reactive: true,
                track_hover: true,
                style_class: rowClass,
            });
            if (label && label.length > 0) {
                row.add_child(createLabel(label, shortcutClass));
            }
            row.add_child(createLabel(value || '', valueClass));
            if (comment && comment.length > 0) {
                row.add_child(createLabel(comment, commentClass));
            }
            row.connect('button-release-event', () => {
                if (this._dbusImpl && id >= 0) {
                    this._dbusImpl.emit_signal(
                        'CandidateSelected',
                        new GLib.Variant('(i)', [id]));
                }
                return Clutter.EVENT_STOP;
            });
            this._candidateCard.add_child(row);
        }

        this._candidateCard.show();
    }

    _isGhosttyWindow(focusWindow) {
        if (!focusWindow) {
            return false;
        }
        const ids = [];
        if (typeof focusWindow.get_wm_class === 'function') {
            ids.push(focusWindow.get_wm_class() || '');
        }
        if (typeof focusWindow.get_wm_class_instance === 'function') {
            ids.push(focusWindow.get_wm_class_instance() || '');
        }
        if (typeof focusWindow.get_gtk_application_id === 'function') {
            ids.push(focusWindow.get_gtk_application_id() || '');
        }
        return ids.some((s) => s.toLowerCase().includes('ghostty'));
    }

    _resolveStageCursorRect(state) {
        const focusWindow = global.display.focus_window;
        const shellScale =
            St.ThemeContext.get_for_stage(global.stage).scale_factor;
        const safeScale = (state.scale && state.scale > 0) ? state.scale : 1.0;
        const hasValidRect = !(state.rectX === 0 && state.rectY === 0 &&
                               state.rectW === 0 && state.rectH === 0);

        if (hasValidRect) {
            let rect;
            if (state.relative && focusWindow) {
                const ratio = shellScale / safeScale;
                rect = new Mtk.Rectangle({
                    x: Math.round(state.rectX * ratio),
                    y: Math.round(state.rectY * ratio),
                    width: Math.round(state.rectW * ratio),
                    height: Math.round(state.rectH * ratio),
                });
                rect = focusWindow.protocol_to_stage_rect(rect);
                const actor = focusWindow.get_compositor_private();
                if (actor) {
                    rect.x += actor.x;
                    rect.y += actor.y;
                }
            } else {
                rect = new Mtk.Rectangle({
                    x: state.rectX,
                    y: state.rectY,
                    width: state.rectW,
                    height: state.rectH,
                });
                if (focusWindow) {
                    rect = focusWindow.protocol_to_stage_rect(rect);
                }
            }

            // Compensate for Ghostty's GTK4 cursor_location fractional-scale
            // bug: Ghostty divides framebuffer cursor coordinates by integer
            // ceil(scale) instead of the actual fractional monitor scale,
            // shrinking positions within the window by scale / ceil(scale).
            if (focusWindow && this._isGhosttyWindow(focusWindow) &&
                typeof global.display.get_monitor_scale === 'function') {
                const frame = focusWindow.get_frame_rect();
                const monIdx = global.display.get_monitor_index_for_rect(frame);
                const monScale = monIdx >= 0
                    ? global.display.get_monitor_scale(monIdx)
                    : 1.0;
                const intScale = Math.ceil(monScale);
                if (monScale > 1.0 && Math.abs(intScale - monScale) > 0.01 &&
                    rect.x >= frame.x && rect.y >= frame.y) {
                    const factor = intScale / monScale;
                    rect = new Mtk.Rectangle({
                        x: Math.round(frame.x + (rect.x - frame.x) * factor),
                        y: Math.round(frame.y + (rect.y - frame.y) * factor),
                        width: Math.max(1, Math.round(rect.width * factor)),
                        height: Math.max(1, Math.round(rect.height * factor)),
                    });
                }
            }

            return rect;
        }

        if (focusWindow) {
            const frame = focusWindow.get_frame_rect();
            return new Mtk.Rectangle({
                x: frame.x + 16,
                y: frame.y + Math.max(0, frame.height - 48),
                width: 1,
                height: FALLBACK_LINE_HEIGHT_PX,
            });
        }

        const monitor = Main.layoutManager.primaryMonitor;
        if (monitor) {
            return new Mtk.Rectangle({
                x: monitor.x + 32,
                y: monitor.y + Math.max(0, monitor.height - 80),
                width: 1,
                height: FALLBACK_LINE_HEIGHT_PX,
            });
        }
        return new Mtk.Rectangle({
            x: 32,
            y: 32,
            width: 1,
            height: FALLBACK_LINE_HEIGHT_PX,
        });
    }

    _positionContainer(state) {
        // Ensure CSS styles are applied before measuring preferred dimensions
        // so first-show height is never under-measured.
        this._container.ensure_style();
        this._preeditCard.ensure_style();
        if (this._candidateCard.visible) {
            this._candidateCard.ensure_style();
        }
        const [, preeditNatW] = this._preeditCard.get_preferred_width(-1);
        const [, preeditNatH] =
            this._preeditCard.get_preferred_height(preeditNatW);
        const preeditH = Math.max(1, Math.ceil(preeditNatH));

        const [, natWidth] = this._container.get_preferred_width(-1);
        const [, natHeight] = this._container.get_preferred_height(natWidth);
        const totalW = Math.max(1, Math.ceil(natWidth));
        const totalH = Math.max(1, Math.ceil(natHeight));
        this._positionWithSize(state, totalW, totalH, preeditH);
    }

    _positionWithSize(state, totalW, totalH, preeditH = totalH) {
        this._repositioning = true;
        try {
            this._lastMeasuredW = totalW;
            this._lastMeasuredH = totalH;
            this._lastMeasuredPreeditH = preeditH;

            const rect = this._resolveStageCursorRect(state);

            let monitorIndex = global.display.get_monitor_index_for_rect(rect);
            if (monitorIndex < 0 ||
                monitorIndex >= Main.layoutManager.monitors.length) {
                monitorIndex = Main.layoutManager.primaryIndex;
            }

            // Use workArea (excludes top bar and bottom/side Ubuntu Dock).
            let workArea = null;
            if (monitorIndex >= 0 &&
                typeof Main.layoutManager.getWorkAreaForMonitor ===
                    'function') {
                workArea =
                    Main.layoutManager.getWorkAreaForMonitor(monitorIndex);
            }
            if (!workArea) {
                const monitor = Main.layoutManager.monitors[monitorIndex] ||
                    Main.layoutManager.primaryMonitor;
                workArea = monitor || {x: 0, y: 0, width: 1920, height: 1080};
            }

            const areaX = workArea.x;
            const areaY = workArea.y;
            const areaRight = workArea.x + workArea.width;
            const areaBottom = workArea.y + workArea.height;

            let lineTop = rect.y;
            let lineBottom;
            if (rect.height <= 0) {
                lineTop = rect.y - FALLBACK_LINE_HEIGHT_PX;
                lineBottom = rect.y;
            } else {
                lineBottom =
                    rect.y + Math.max(rect.height, FALLBACK_LINE_HEIGHT_PX);
            }

            const shellScale =
                St.ThemeContext.get_for_stage(global.stage).scale_factor;
            const placement = computeVerticalPlacement({
                lineTop,
                lineBottom,
                totalH,
                preeditH,
                areaY,
                areaBottom,
                shellScale,
                sessionFlippedAbove: this._sessionFlippedAbove,
                sessionAnchorLineTop: this._sessionAnchorLineTop,
            });
            this._sessionFlippedAbove = placement.sessionFlippedAbove;
            this._sessionAnchorLineTop = placement.sessionAnchorLineTop;

            const {flippedAbove, chosenY} = placement;
            this._setCardStackOrder(flippedAbove);

            let chosenX = rect.x;
            if (chosenX + totalW > areaRight - SCREEN_MARGIN_PX) {
                chosenX = areaRight - SCREEN_MARGIN_PX - totalW;
            }
            if (chosenX < areaX + SCREEN_MARGIN_PX) {
                chosenX = areaX + SCREEN_MARGIN_PX;
            }

            this._container.set_position(
                Math.round(chosenX), Math.round(chosenY));
            this._container.show();
            const parent = this._container.get_parent();
            if (parent) {
                parent.set_child_above_sibling(this._container, null);
            }
        } finally {
            this._repositioning = false;
        }
    }

    destroy() {
        this._destroyed = true;
        this._lastState = null;
        this._sessionFlippedAbove = false;
        this._sessionAnchorLineTop = null;

        if (this._ownerId) {
            Gio.bus_unown_name(this._ownerId);
            this._ownerId = 0;
        }
        if (this._dbusImpl) {
            this._dbusImpl.unexport();
            this._dbusImpl = null;
        }
        if (this._fcitxWatchId) {
            Gio.bus_unwatch_name(this._fcitxWatchId);
            this._fcitxWatchId = 0;
        }
        if (this._focusWindowSignalId) {
            global.display.disconnect(this._focusWindowSignalId);
            this._focusWindowSignalId = 0;
        }
        if (this._allocSignalId && this._container) {
            this._container.disconnect(this._allocSignalId);
            this._allocSignalId = 0;
        }
        if (this._colorSchemeSignalId && this._interfaceSettings) {
            this._interfaceSettings.disconnect(this._colorSchemeSignalId);
            this._colorSchemeSignalId = 0;
        }
        this._interfaceSettings = null;
        if (this._container) {
            Main.layoutManager.removeChrome(this._container);
            this._container.destroy();
            this._container = null;
            this._preeditCard = null;
            this._segmentsBox = null;
            this._candidateCard = null;
        }
    }
}

export default class MozcFloatingPreeditExtension extends Extension {
    enable() {
        this._service = new PreeditOverlayService();
    }

    disable() {
        if (this._service) {
            this._service.destroy();
            this._service = null;
        }
    }
}
