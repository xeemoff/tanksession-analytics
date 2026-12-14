import { Button } from './Button';
import { useEffect, useState, type ReactNode } from 'react';
import { HistoryBattle, HistorySort, Selection, Snapshot } from './contracts';
import { OutcomeLabel } from './OutcomeLabel';
import { formatNumber, mapLabel, timeLabel } from './format';
import { vehicleLabel } from './vehicleLabel';
import { metadataLabel } from './VehicleCards';

const sortHints: Record<HistorySort, string> = {
  time_desc: 'Сначала покажет последние полученные результаты.',
  time_asc: 'Сначала покажет самые ранние результаты.',
  damage_desc: 'Сначала покажет бои с самым высоким уроном.',
  xp_desc: 'Сначала покажет бои с наибольшим полученным опытом. В него могут входить бонусы.',
  credits_desc: 'Сначала покажет бои с наибольшим итогом кредитов после расходов.'
};

function BattleDetails({ battle, onBack }: { battle: HistoryBattle; onBack: () => void }) {
  const [tab, setTab] = useState<'battle' | 'economy'>('battle');
  const item = (label: string, value: ReactNode, detail?: string) => <div className="detail-metric" key={label}><span>{label}</span><strong>{value}</strong>{detail && <small>{detail}</small>}</div>;
  return <section className="battle-detail" aria-label="Подробности боя">
    <div className="section-heading"><h2>{vehicleLabel(battle.vehicle, battle.vehicle_label) + ' · ' + timeLabel(battle.timestamp)}</h2><Button type="button" hint="Вернёт на ту же страницу истории с прежним поиском и сортировкой." onClick={onBack}>К списку боёв</Button></div>
    <div className="insight-switch" role="group" aria-label="Показатели боя">
      <Button type="button" hint="Покажет исход боя, карту, урон, попадания и помощь союзникам." aria-pressed={tab === 'battle'} className={tab === 'battle' ? 'active' : ''} onClick={() => setTab('battle')}>Бой и стрельба</Button>
      <Button type="button" hint="Покажет базовый и бонусный опыт, а также кредиты до и после расходов, если эти данные есть." aria-pressed={tab === 'economy'} className={tab === 'economy' ? 'active' : ''} onClick={() => setTab('economy')}>Опыт и экономика</Button>
    </div>
    <div className="detail-grid">
      {tab === 'battle' ? <>
        {item('Исход', <OutcomeLabel outcome={battle.outcome} />)}
        {item('Урон', formatNumber(battle.damage))}
        {item('Карта', mapLabel(battle.map_label || battle.map))}
        {item('Уничтожено', formatNumber(battle.kills ?? null))}
        {item('Выжил', battle.survived === undefined || battle.survived === null ? '—' : battle.survived ? 'Да' : 'Нет')}
        {item('Выстрелы / попадания / пробития', [battle.shots, battle.direct_hits, battle.penetrations].map(v => formatNumber(v ?? null)).join(' / '))}
        {item('Помощь разведкой', formatNumber(battle.assistance_radio ?? null))}
        {item('Помощь по гусенице', formatNumber(battle.assistance_track ?? null))}
      </> : <>
        {item('Опыт из результата', formatNumber(battle.xp), 'Может включать бонусы')}
        {item('Базовый опыт', formatNumber(battle.xp_base ?? null), 'Если базовый опыт известен')}
        {item('Бонусный опыт', formatNumber(battle.xp_bonus ?? null), 'Сверх базового опыта после корректировок')}
        {item('Начислено кредитов', formatNumber(battle.credits_gross ?? null))}
        {item('Итог кредитов', formatNumber(battle.credits_net ?? null), 'Фактические списания в кредитах. Запасы со склада не оцениваются.')}
      </>}
    </div>
    {('vehicle_tier' in battle || 'vehicle_class' in battle || 'vehicle_nation' in battle) && <p className="battle-metadata">{metadataLabel(battle)}</p>}
    <p className="trend-note">Время — получение результата. Тире означает, что поле не получено. Старые записи сохраняются без вымышленных значений.</p>
  </section>;
}

export type HistoryFilter = (filter: Pick<Selection, 'history_query' | 'history_sort'>, source: 'enter' | 'button') => void;

const searchHint = 'Введите часть названия машины или карты, например «Т-34» или «Степи». Можно искать по исходу боя — «победа», «ничья» или «поражение». Нажмите Enter или «Найти».';

export function BattleHistory({ snapshot, onPage, onFilter, busy = false }: {
  snapshot: Snapshot; onPage?: (page: number) => void; busy?: boolean;
  onFilter?: HistoryFilter;
}) {
  const [page, setPage] = useState(0);
  const [details, setDetails] = useState<HistoryBattle | null>(null);
  const [query, setQuery] = useState(snapshot.selection.history_query || '');
  const sort = snapshot.selection.history_sort || 'time_desc';
  useEffect(() => { setDetails(null); setQuery(snapshot.selection.history_query || ''); }, [snapshot.history, snapshot.selection.history_query]);
  const history = snapshot.history;
  const pagination = snapshot.pagination;
  const pages = pagination ? pagination.pages : Math.max(1, Math.ceil(history.length / 5));
  const current = pagination ? pagination.page : Math.min(page, pages - 1);
  const rows = pagination ? history : history.slice(current * 5, (current + 1) * 5);
  const navigate = (next: number) => { setDetails(null); if (pagination) onPage?.(next); else setPage(next); };
  const filter = (nextSort: HistorySort = sort, nextQuery = query, source: 'enter' | 'button' = 'button') =>
    onFilter?.({ history_query: nextQuery.trim(), history_sort: nextSort }, source);
  const waiting = busy ? 'Дождитесь обновления истории.' : '';
  const filterBlocked = waiting || (!onFilter ? 'Для этой истории поиск и сортировка недоступны.' : '');
  const pageBlocked = waiting || (pagination && !onPage ? 'Для этой истории переход по страницам недоступен.' : '');
  const atStart = pageBlocked || (current === 0 ? 'Вы уже на первой странице истории.' : '');
  const atEnd = pageBlocked || (current + 1 >= pages ? 'Вы уже на последней странице истории.' : '');
  if (details) return <BattleDetails battle={details} onBack={() => setDetails(null)} />;
  return <section className="history-section">
    <div className="section-heading"><h2>{pagination ? 'История боёв' : 'Последние бои'}</h2><span className="small muted">{pagination ? pagination.total + (snapshot.selection.history_query ? ' найдено из ' + snapshot.summary.battles : ' записей · выбранная техника') : 'До 12 последних результатов'}</span></div>
    {'history_sort' in snapshot.selection && <div className="history-controls">
      <div className="history-search" role="search" aria-label="Поиск по истории боёв">
        <label className="search-field"><span className="sr-only">Поиск по всей истории</span>
          <input type="search" id="history-query" data-hint={filterBlocked || searchHint} maxLength={64} value={query} className={busy || !onFilter ? 'is-disabled' : ''}
            disabled={busy || !onFilter} placeholder="Т-34, Степи или ничья…" onChange={event => setQuery(event.target.value)}
            onKeyDown={event => {
              if (event.key !== 'Enter' || event.nativeEvent.isComposing || event.repeat) return;
              event.preventDefault();
              filter(sort, event.currentTarget.value, 'enter');
            }} />
        </label>
        <Button type="button" hint={filterBlocked || 'Ищет по всем страницам выбранной техники. «Ничья» и «ничья» дадут одинаковый результат. Общая статистика останется прежней.'} disabled={busy || !onFilter} onClick={() => filter()}>Найти</Button>
        {(query || snapshot.selection.history_query) && <Button type="button" hint={filterBlocked || 'Очистит запрос и покажет все бои выбранной техники в том же порядке.'} disabled={busy || !onFilter} onClick={() => { setQuery(''); filter(sort, ''); }}>Сбросить поиск</Button>}
      </div>
      <div className="insight-switch history-sort" role="group" aria-label="Сортировка всей истории">
        {([['time_desc', 'Новые'], ['time_asc', 'Старые'], ['damage_desc', 'Урон'], ['xp_desc', 'Опыт'], ['credits_desc', 'Кредиты']] as const).map(([key, label]) => <Button type="button" key={key} hint={filterBlocked || sortHints[key]} aria-pressed={sort === key} className={sort === key ? 'active' : ''} disabled={busy || !onFilter} onClick={() => filter(key)}>{label}</Button>)}
      </div>
    </div>}
    <div role="table" aria-label="Последние бои" className="history-table">
      <div role="row" className="history-row history-head"><span role="columnheader" className="col-time">Получен результат</span><span role="columnheader" className="col-vehicle">Техника</span><span role="columnheader" className="col-result">Исход</span><span role="columnheader" className="col-damage">Урон</span><span role="columnheader" className="col-xp" data-hint="Опыт из результата может включать бонусы. Известные базовый и бонусный опыт доступны в подробностях.">Полученный опыт</span><span role="columnheader" className="col-details">Подробнее</span></div>
      <div className="history-scroll">
        {rows.map((battle, index) => <div role="row" className="history-row" key={battle.timestamp + ':' + index}>
          <span role="cell" className="col-time muted">{timeLabel(battle.timestamp)}</span>
          <span role="cell" className="col-vehicle" data-hint={vehicleLabel(battle.vehicle, battle.vehicle_label)}>{vehicleLabel(battle.vehicle, battle.vehicle_label)}</span>
          <span role="cell" className="col-result"><OutcomeLabel outcome={battle.outcome} /></span>
          <span role="cell" className="col-damage numeric">{formatNumber(battle.damage)}</span>
          <span role="cell" className="col-xp numeric muted">{formatNumber(battle.xp)}</span>
          <span role="cell" className="col-details"><Button type="button" hint="Покажет подробности этого боя, включая карту, стрельбу, опыт и кредиты." className="detail-button" aria-label={'Подробности боя ' + (current * 5 + index + 1)} onClick={() => setDetails(battle)}>Открыть</Button></span>
        </div>)}
      </div>
    </div>
    {rows.length === 0 && <div className="history-no-results" role="status"><strong>Совпадений не найдено</strong><span>Измените запрос или сбросьте поиск. Общая статистика выше относится ко всей выбранной технике.</span></div>}
    <div className="page-controls history-pages">
      <Button type="button" hint={atStart || 'Перейдёт на первую страницу с текущим поиском и сортировкой.'} aria-label="Первая страница боёв" disabled={busy || current === 0 || (!!pagination && !onPage)} onClick={() => navigate(0)}>В начало</Button>
      <Button type="button" hint={atStart || 'Покажет предыдущую страницу боёв.'} aria-label="Предыдущая страница боёв" disabled={busy || current === 0 || (!!pagination && !onPage)} onClick={() => navigate(current - 1)}>Назад</Button>
      <span data-testid="history-page">{String(current + 1) + ' / ' + pages}</span>
      <Button type="button" hint={atEnd || 'Покажет следующую страницу боёв.'} aria-label="Следующая страница боёв" disabled={busy || current + 1 >= pages || (!!pagination && !onPage)} onClick={() => navigate(current + 1)}>Далее</Button>
      <Button type="button" hint={atEnd || 'Перейдёт на последнюю страницу с текущим поиском и сортировкой.'} aria-label="Последняя страница боёв" disabled={busy || current + 1 >= pages || (!!pagination && !onPage)} onClick={() => navigate(pages - 1)}>В конец</Button>
    </div>
    {'history_sort' in snapshot.selection && <p className="chart-footnote">Поиск и сортировка применяются ко всей выбранной истории, до разбиения на страницы. Неизвестные значения — в конце списка.</p>}
  </section>;
}
