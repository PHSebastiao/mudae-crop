import { useLayoutEffect, useRef, useState } from 'react';
import type { KeyboardEvent } from 'react';
import { Check } from 'lucide-react';
import type { Border } from '../core/document';
import { parseHexColor } from '../core/color';
import { withWhiteFirst, type PaletteColor } from '../core/palette';
import { wholePercent } from '../core/format';
import { useI18n } from '../hooks/useI18n';
import { HexInput } from './HexInput';
import { NumberField } from './NumberField';

/** Ink of the check drawn over a swatch: whichever of white or the app ink
 *  contrasts more with the swatch colour, so the mark never depends on it. */
function checkInk(hex: string): string {
  const rgb = parseHexColor(hex);
  if (!rgb) return '#FFFFFF';
  const channel = (value: number) => {
    const c = value / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  };
  const luminance = 0.2126 * channel(rgb.r) + 0.7152 * channel(rgb.g) + 0.0722 * channel(rgb.b);
  return luminance > 0.197 ? '#17151C' : '#FFFFFF';
}

interface BorderBarProps {
  readonly border: Border;
  readonly palette: readonly PaletteColor[];
  readonly hasSource: boolean;
  readonly onColor: (color: string) => void;
  readonly onWidth: (width: number) => void;
  readonly onCopy: (hex: string) => void;
  readonly onRecalc: () => void;
}

export function BorderBar({
  border,
  palette,
  hasSource,
  onColor,
  onWidth,
  onCopy,
  onRecalc,
}: BorderBarProps) {
  const { locale, t } = useI18n();
  const swatches = hasSource ? withWhiteFirst(palette) : [];
  const selectedIndex = swatches.findIndex((color) => color.hex === border.color);
  // One tab stop for the whole picker: the selected swatch, or the first when
  // the Border holds a colour outside the Palette (typed hex, for example).
  const tabbableIndex = selectedIndex >= 0 ? selectedIndex : 0;
  const listRef = useRef<HTMLDivElement | null>(null);
  // The selection ring is one element that travels, so it needs the centre of
  // the selected swatch in the palette's own coordinates. Swatches wrap, so
  // the position is re-measured whenever the palette resizes.
  const [ring, setRing] = useState<{ x: number; y: number } | null>(null);

  useLayoutEffect(() => {
    const list = listRef.current;
    if (!list) return;

    const measure = () => {
      const selected = list.querySelector<HTMLElement>('.palette-swatch.selected');
      setRing(
        selected
          ? {
              x: selected.offsetLeft + selected.offsetWidth / 2,
              y: selected.offsetTop + selected.offsetHeight / 2,
            }
          : null,
      );
    };

    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(measure);
    observer.observe(list);
    return () => observer.disconnect();
  }, [border.color, hasSource, palette]);

  // Arrow keys step through the swatches and select each one, the way a radio
  // group works; Home/End jump to the ends.
  const handleKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (swatches.length === 0) return;
    const steps: Record<string, number | 'first' | 'last'> = {
      ArrowRight: 1,
      ArrowDown: 1,
      ArrowLeft: -1,
      ArrowUp: -1,
      Home: 'first',
      End: 'last',
    };
    const step = steps[event.key];
    if (step === undefined) return;
    event.preventDefault();
    const buttons = Array.from(
      listRef.current?.querySelectorAll<HTMLButtonElement>('.palette-swatch') ?? [],
    );
    if (buttons.length === 0) return;
    const focused = buttons.indexOf(document.activeElement as HTMLButtonElement);
    const from = focused >= 0 ? focused : tabbableIndex;
    const count = swatches.length;
    const next = step === 'first' ? 0 : step === 'last' ? count - 1 : (from + step + count) % count;
    buttons[next]?.focus();
    onColor(swatches[next].hex);
  };

  return (
    <footer className="border-bar" id="tour-border">
      <div className="border-row">
        <span className="label">{t('border.label')}</span>
        <div className="current-color">
          <span className="swatch" style={{ background: border.color }} />
          <HexInput value={border.color} onCommit={onColor} label={t('border.hexLabel')} />
          <button
            type="button"
            className="copy"
            onClick={() => onCopy(border.color)}
            title={t('border.copyTitle')}
          >
            {t('border.copy')}
          </button>
        </div>
        <span className="field">
          <NumberField value={border.width} onCommit={onWidth} label={t('border.widthLabel')} />
          <span className="unit">px</span>
        </span>
        <span className="border-sep" aria-hidden="true" />
        <div
          className="palette"
          ref={listRef}
          role="radiogroup"
          aria-label={t('border.palette')}
          title={t('border.palette')}
          onKeyDown={handleKeyDown}
        >
          <span
            className="palette-ring"
            aria-hidden="true"
            data-visible={ring ? 'true' : 'false'}
            style={ring ? { transform: `translate3d(${ring.x}px, ${ring.y}px, 0)` } : undefined}
          />
          {swatches.map((color, index) => {
            const selected = color.hex === border.color;
            return (
              <button
                key={color.hex}
                type="button"
                role="radio"
                aria-checked={selected}
                tabIndex={index === tabbableIndex ? 0 : -1}
                className={`palette-swatch${selected ? ' selected' : ''}`}
                style={{ background: color.hex }}
                title={
                  color.count === 0
                    ? color.hex
                    : `${color.hex} · ${wholePercent(color.share * 100, locale)}`
                }
                aria-label={t('border.swatchLabel', { hex: color.hex })}
                onClick={() => onColor(color.hex)}
                disabled={!hasSource}
              >
                <Check
                  className="palette-check"
                  size={18}
                  strokeWidth={3}
                  style={{ color: checkInk(color.hex) }}
                  aria-hidden="true"
                />
              </button>
            );
          })}
          {swatches.length === 0 && <span className="muted">{t('border.empty')}</span>}
        </div>
        <button
          type="button"
          className="recalc"
          onClick={onRecalc}
          disabled={!hasSource}
          title={t('border.recalcTitle')}
        >
          {t('border.recalc')}
        </button>
      </div>
    </footer>
  );
}
