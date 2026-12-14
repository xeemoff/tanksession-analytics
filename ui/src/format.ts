export function formatNumber(value: number | null, digits = 0): string {
  if (value === null || !Number.isFinite(value)) return '—';
  const fixed = value.toFixed(digits).split('.');
  return fixed[0].replace(/\B(?=(\d{3})+(?!\d))/g, ' ') + (fixed.length > 1 ? ',' + fixed[1] : '');
}
export function signed(value: number | null, suffix = ''): string {
  if (value === null) return '—';
  return (value > 0 ? '+' : '') + formatNumber(value, 1) + suffix;
}
export function mapLabel(value?: string | null): string {
  if (!value) return '—';
  if (value === 'unknown') return 'Карта неизвестна';
  return value.replace(/^arena:(\d+)$/, 'Карта №$1');
}

// Summary rows carry the full map key in "label". The same snapshot has the
// observed names for these keys, including maps outside the current history page.
export function mapGroupLabel(key: string, groups: ReadonlyArray<{ key: string; label: string }> = []): string {
  const name = groups.find(group => group.key === key)?.label;
  if (!name || name === key) return mapLabel(key);
  if (groups.some(group => group.key !== key && group.label === name)) {
    return name + ' · ' + key.replace(/^arena:(\d+)$/, '№$1');
  }
  return name;
}
export function timeLabel(timestamp: number): string {
  const date = new Date(timestamp * 1000);
  const pad = (value: number) => value < 10 ? '0' + value : String(value);
  return pad(date.getDate()) + '.' + pad(date.getMonth() + 1) + ' · ' + pad(date.getHours()) + ':' + pad(date.getMinutes());
}
export const outcomeLabel: Record<string, string> = { win: 'Победа', loss: 'Поражение', draw: 'Ничья', unknown: 'Неизвестно' };
