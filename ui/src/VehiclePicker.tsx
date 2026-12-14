import { Button } from './Button';
import { useEffect, useRef, useState } from 'react';
import { Snapshot } from './contracts';
import { vehicleLabel, vehicleLabelFor } from './vehicleLabel';
const PAGE_SIZE = 5;

export function VehiclePicker({ vehicles, selected, disabled, onSelect, context = 'filter' }: {
  vehicles: Snapshot['vehicles']; selected: string; disabled: boolean; context?: 'filter' | 'goal'; onSelect: (vehicle: string) => void;
}) {
  const goal = context === 'goal';
  const pickerHint = goal ? 'Выберите машину, для которой хотите задать цель по урону.'
    : 'Выберите одну машину для сравнения серий или всю технику для общей статистики. Этот выбор влияет и на экспорт CSV.';
  const [open, setOpen] = useState(false);
  const [page, setPage] = useState(0);
  const [query, setQuery] = useState('');
  const filtered = vehicles.filter(vehicle => vehicleLabel(vehicle.name, vehicle.label).toLocaleLowerCase().includes(query.trim().toLocaleLowerCase()));
  const pages = Math.max(1, Math.ceil(filtered.length / PAGE_SIZE));
  const current = Math.min(page, pages - 1);
  const wrap = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const outside = (event: MouseEvent) => { if (!wrap.current?.contains(event.target as Node)) setOpen(false); };
    document.addEventListener('mousedown', outside);
    return () => document.removeEventListener('mousedown', outside);
  }, [open]);
  useEffect(() => { if (disabled) setOpen(false); }, [disabled]);
  const choose = (name: string) => { setOpen(false); onSelect(name); };
  return <div className="vehicle-picker" ref={wrap} onKeyDown={event => {
    if (event.key === 'Escape' && open) {
      event.preventDefault(); event.stopPropagation(); setOpen(false);
      wrap.current?.querySelector<HTMLButtonElement>('.picker-trigger')?.focus();
      return;
    }
    if (open && ['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
      if (event.target instanceof HTMLInputElement && ['Home', 'End'].includes(event.key)) return;
      const options = Array.from(wrap.current?.querySelectorAll<HTMLButtonElement>('[role="option"]') || []);
      if (!options.length) return;
      event.preventDefault();
      const currentIndex = options.indexOf(document.activeElement as HTMLButtonElement);
      const index = event.key === 'Home' ? 0 : event.key === 'End' ? options.length - 1
        : event.key === 'ArrowDown' ? (currentIndex + 1) % options.length : (currentIndex + options.length - 1) % options.length;
      options[index].focus();
    }
  }}>
    <span className="field-label">ТЕХНИКА</span>
    <Button className="picker-trigger" type="button" aria-haspopup="listbox" aria-expanded={open}
      hint={open ? 'Закроет список и оставит текущий выбор.' : pickerHint} aria-label="Выбрать танк" disabled={disabled} onClick={() => { setPage(0); setQuery(''); setOpen(!open); }}>
      <span className="picker-label">{selected ? vehicleLabelFor(selected, vehicles) : 'Вся техника'}</span><span className="chevron">v</span>
    </Button>
    {open && <div className="picker-menu">
      <label className="picker-search search-field"><span className="sr-only">Поиск техники</span><input data-hint="Введите часть названия, чтобы найти машину в списке." type="search" value={query} maxLength={64} placeholder="Найти технику…" onChange={event => { setQuery(event.target.value); setPage(0); }} /></label>
      <div className="picker-options" role="listbox" aria-label="Техника">
      <Button type="button" hint={goal ? 'Снимет выбор машины. Чтобы сохранить цель, выберите одну машину.' : 'Покажет общую статистику по всем машинам.'} role="option" aria-selected={!selected} onClick={() => choose('')}>Вся техника</Button>
      {filtered.slice(current * PAGE_SIZE, (current + 1) * PAGE_SIZE).map(vehicle => <Button type="button" role="option" aria-selected={selected === vehicle.name}
        key={vehicle.name} hint={(goal ? 'Выберет машину для цели' : 'Покажет статистику одной машины') + ' — ' + vehicleLabel(vehicle.name, vehicle.label) + '. Число справа показывает, сколько боёв сохранено.'} onClick={() => choose(vehicle.name)}><span className="picker-label">{vehicleLabel(vehicle.name, vehicle.label)}</span><span className="muted">{vehicle.battles}</span></Button>)}
      </div>
      {filtered.length === 0 && <p className="picker-empty" role="status">Совпадений нет</p>}
      {pages > 1 && <div className="page-controls picker-pages">
        <Button type="button" hint={current === 0 ? 'Вы уже на первой странице списка.' : 'Покажет предыдущую страницу списка техники.'} aria-label="Предыдущая страница техники" disabled={current === 0} onClick={() => setPage(current - 1)}>Назад</Button>
        <span>{String(current + 1) + ' / ' + pages}</span>
        <Button type="button" hint={current + 1 >= pages ? 'Вы уже на последней странице списка.' : 'Покажет следующую страницу списка техники.'} aria-label="Следующая страница техники" disabled={current + 1 >= pages} onClick={() => setPage(current + 1)}>Далее</Button>
      </div>}
    </div>}
  </div>;
}
