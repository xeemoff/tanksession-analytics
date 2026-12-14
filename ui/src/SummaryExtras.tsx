import { Button } from './Button';
import { ReactNode, useState } from 'react';
import { ExtendedMetrics, Snapshot } from './contracts';
import { formatNumber, mapGroupLabel, signed, timeLabel } from './format';

export function EconomyMetrics({ fields, battles }: { fields: ExtendedMetrics['fields']; battles: number }) {
  const rows: Array<{ key: keyof ExtendedMetrics['fields']; label: string; detail: string }> = [
    { key: 'xp_base', label: 'Средний базовый опыт', detail: 'По известным значениям.' },
    { key: 'xp_bonus', label: 'Средний бонусный опыт', detail: 'Сверх базового опыта после корректировок.' },
    { key: 'credits_gross', label: 'Кредиты начислены в среднем', detail: 'До расходов, если значение получено.' },
    { key: 'credits_net', label: 'Итог кредитов в среднем', detail: 'Фактические списания в кредитах. Запасы со склада не оцениваются.' }
  ];
  return <div className="detail-grid">
    {rows.map(({ key, label, detail }) => {
      const field = fields[key];
      return <div className="detail-metric" key={key} data-testid={'economy-' + key}>
        <span>{label}</span><strong>{formatNumber(field?.average ?? null)}</strong>
        <small>{'Известно в ' + (field?.samples ?? 0) + ' из ' + battles + ' боёв. ' + detail}</small>
      </div>;
    })}
  </div>;
}

export function ExtendedMetricsView({ snapshot }: { snapshot: Snapshot }) {
  const [tab, setTab] = useState<'combat' | 'economy' | 'maps'>('combat');
  const [page, setPage] = useState(0);
  const metrics = snapshot.metrics;
  if (!metrics) return <div className="chart-empty"><strong>Дополнительные показатели недоступны</strong><span>Источник пока не передаёт эти поля.</span></div>;
  const metric = (label: string, value: string, samples: number, detail: string) => <div className="detail-metric" key={label}><span>{label}</span><strong>{value}</strong><small>{'Известно в ' + samples + ' из ' + snapshot.summary.battles + ' боёв. ' + detail}</small></div>;
  const percent = (value: number | null) => value === null ? '—' : formatNumber(value, 1) + '%';
  const pages = Math.max(1, Math.ceil(metrics.maps.length / 5));
  const current = Math.min(page, pages - 1);
  const mappedBattles = metrics.maps.reduce((sum, row) => sum + row.summary.battles, 0);
  return <section className="extended-metrics" aria-label="Дополнительные показатели">
    <div className="insight-switch" role="group" aria-label="Группа показателей">
      <Button type="button" hint="Покажет выживаемость, долю попаданий и пробитий, а также среднее число уничтоженных машин за бой." className={tab === 'combat' ? 'active' : ''} aria-pressed={tab === 'combat'} onClick={() => setTab('combat')}>Бой и стрельба</Button>
      <Button type="button" hint="Покажет средний базовый и бонусный опыт, а также кредиты до и после расходов за бой." className={tab === 'economy' ? 'active' : ''} aria-pressed={tab === 'economy'} onClick={() => setTab('economy')}>Опыт и кредиты</Button>
      <Button type="button" hint="Покажет до 12 карт с наибольшим числом боёв, долю побед и средний урон на каждой из них." className={tab === 'maps' ? 'active' : ''} aria-pressed={tab === 'maps'} onClick={() => { setTab('maps'); setPage(0); }}>Карты</Button>
      {tab === 'maps' && <span className="map-coverage" data-hint="Учитываются все страницы таблицы. Бои без карты остаются в общей статистике.">
        {'Боёв в таблице · ' + formatNumber(mappedBattles) + ' из ' + formatNumber(snapshot.summary.battles)}
      </span>}
    </div>
    {tab === 'combat' && <div className="detail-grid">
      {metric('Уничтожено в среднем', formatNumber(metrics.fields.kills.average, 2), metrics.fields.kills.samples, 'По известным значениям.')}
      {metric('Выживаемость', percent(metrics.survival.rate), metrics.survival.samples, 'Выжил в ' + metrics.survival.survived + ' боях.')}
      {metric('Попадания от выстрелов', percent(metrics.accuracy.rate), metrics.accuracy.samples, metrics.accuracy.hits + ' попаданий / ' + metrics.accuracy.shots + ' выстрелов.')}
      {metric('Пробития от попаданий', percent(metrics.penetration.rate), metrics.penetration.samples, metrics.penetration.penetrations + ' пробитий / ' + metrics.penetration.hits + ' попаданий.')}
    </div>}
    {tab === 'economy' && <EconomyMetrics fields={metrics.fields} battles={snapshot.summary.battles} />}
    {tab === 'maps' && <>
      {metrics.maps.length === 0 ? <div className="chart-empty"><strong>Карты ещё не определены</strong><span>Записи без карты остаются в общей истории.</span></div> : <div className="history-table compact-summary" role="table" aria-label="Результаты по картам">
        <div className="history-row history-head" role="row"><span role="columnheader">Карта</span><span role="columnheader">Бои</span><span role="columnheader">Побед, %</span><span role="columnheader">Ср. урон</span></div>
        {metrics.maps.slice(current * 5, (current + 1) * 5).map(row => <div key={row.label} className="history-row" role="row">
          <span role="cell">{mapGroupLabel(row.label, snapshot.analytics?.dimensions.maps)}</span>
          <span role="cell">{row.summary.battles}</span><span role="cell">{formatNumber(row.summary.win_rate, 1)}</span>
          <span role="cell">{formatNumber(row.summary.avg_damage)}</span>
        </div>)}
      </div>}
      <div className="page-controls">
        <Button type="button" hint={current === 0 ? 'Вы уже на первой странице списка карт.' : 'Покажет предыдущую страницу списка карт.'} aria-label="Предыдущая страница карт" disabled={current === 0} onClick={() => setPage(current - 1)}>Назад</Button>
        <span>{String(current + 1) + ' / ' + pages}</span>
        <Button type="button" hint={current + 1 >= pages ? 'Вы уже на последней странице списка карт.' : 'Покажет следующую страницу списка карт.'} aria-label="Следующая страница карт" disabled={current + 1 >= pages} onClick={() => setPage(current + 1)}>Далее</Button>
      </div>
    </>}
    <p className="trend-note">{tab === 'maps'
      ? 'В таблице до 12 карт с наибольшим числом боёв. Бои без карты входят в общий итог. Если название неизвестно, показан номер карты.'
      : 'У каждой метрики своя полнота данных. Тире означает, что игра не передала значение. Ноль учитывается в расчёте.'}</p>
  </section>;
}

const sessionReasons = {
  choose_vehicle: 'Выберите одну машину для сравнения сессий.',
  insufficient_data: 'Для сравнения нужно не менее 10 боёв в каждой из двух последних сессий.',
  incomplete: 'Урон известен не во всех боях двух сессий. Сравнение пока недоступно.',
  mixed_modes: 'В двух сессиях различаются или смешаны игровые режимы. Сравнение не выполняется.',
  mode_unknown: 'Режим части боёв неизвестен. Сравнение пока недоступно.',
  identity_ambiguous: 'Название связано с разной техникой. Для сравнения выберите машину с подтверждённым идентификатором. Старая история сохранена.',
  ready: 'Сравнение двух последних сессий на одной машине.'
};

export function SessionsView({ snapshot }: { snapshot: Snapshot }) {
  const [tab, setTab] = useState<'compare' | 'list'>('compare');
  const [page, setPage] = useState(0);
  const sessions = snapshot.sessions;
  if (!sessions) return <div className="chart-empty"><strong>Сессии недоступны в этой версии источника</strong></div>;
  const c = sessions.comparison;
  const pages = Math.max(1, Math.ceil(sessions.items.length / 4));
  const current = Math.min(page, pages - 1);
  return <section className="sessions-view" aria-label="Сессии">
    <div className="insight-switch" role="group" aria-label="Режим сессий">
      <Button type="button" hint="Сравнит урон за две последние сессии. В каждой нужно хотя бы 10 боёв на одной и той же машине в одном режиме." className={tab === 'compare' ? 'active' : ''} aria-pressed={tab === 'compare'} onClick={() => setTab('compare')}>Сравнение сессий</Button>
      <Button type="button" hint="Покажет время, число боёв, средний урон и медиану урона для каждой сессии." className={tab === 'list' ? 'active' : ''} aria-pressed={tab === 'list'} onClick={() => setTab('list')}>Последние сессии</Button>
    </div>
    {tab === 'compare' ? <>
      <p className="session-verdict" role="status">{sessionReasons[c.status]}</p>
      <p className="muted small">{'Бои: текущая ' + c.current_battles + ' · предыдущая ' + c.previous_battles + ' · минимум ' + c.minimum_battles + ' в каждой.'}</p>
      {c.status === 'ready' && <div className="history-table compact-summary session-comparison" role="table" aria-label="Сравнение двух сессий">
        <div className="history-row history-head" role="row"><span role="columnheader">Показатель</span><span role="columnheader">Предыдущая</span><span role="columnheader">Текущая</span><span role="columnheader">Разница</span></div>
        <div className="history-row" role="row"><span role="cell">Средний урон</span><span role="cell">{formatNumber(c.previous_average, 1)}</span><span role="cell">{formatNumber(c.current_average, 1)}</span><span role="cell">{signed(c.delta_average)}</span></div>
        <div className="history-row" role="row"><span role="cell">Медиана урона</span><span role="cell">{formatNumber(c.previous_median, 1)}</span><span role="cell">{formatNumber(c.current_median, 1)}</span><span role="cell">{signed(c.delta_median)}</span></div>
      </div>}
      <p className="trend-note">Разница описывает записанные результаты и сама по себе не доказывает изменение навыка. Состав противников и условия боёв здесь не учитываются.</p>
    </> : <>
      <div className="history-table compact-summary" role="table" aria-label="Последние сессии">
        <div className="history-row history-head" role="row"><span role="columnheader">Получение результатов</span><span role="columnheader">Бои</span><span role="columnheader">Ср. урон</span><span role="columnheader">Медиана</span></div>
        {sessions.items.slice(current * 4, (current + 1) * 4).map((item, index) => <div className="history-row" role="row" key={item.started_at + ':' + index}><span role="cell">{timeLabel(item.started_at) + ' — ' + timeLabel(item.ended_at)}</span><span role="cell">{item.summary.battles}</span><span role="cell">{formatNumber(item.summary.avg_damage)}</span><span role="cell">{formatNumber(item.median_damage)}</span></div>)}
      </div>
      {sessions.items.length === 0 && <p className="session-verdict">Сохранённых сессий пока нет.</p>}
      <div className="page-controls">
        <Button type="button" hint={current === 0 ? 'Вы уже на первой странице списка сессий.' : 'Покажет предыдущую страницу списка сессий.'} disabled={current === 0} aria-label="Предыдущая страница сессий" onClick={() => setPage(current - 1)}>Назад</Button>
        <span>{String(current + 1) + ' / ' + pages}</span>
        <Button type="button" hint={current + 1 >= pages ? 'Вы уже на последней странице списка сессий.' : 'Покажет следующую страницу списка сессий.'} disabled={current + 1 >= pages} aria-label="Следующая страница сессий" onClick={() => setPage(current + 1)}>Далее</Button>
      </div>
    </>}
    <p className="trend-note">Сессии разделены перерывом от 60 минут по времени получения результатов. Это условная группировка: поздний результат может попасть в следующую сессию.</p>
  </section>;
}

export function SummaryView({ snapshot, children }: { snapshot: Snapshot; children: ReactNode }) {
  const [tab, setTab] = useState<'overview' | 'metrics' | 'sessions'>('overview');
  return <>
    <div className="summary-tabs insight-switch" role="group" aria-label="Раздел сводки">
      <Button type="button" hint="Покажет итоги боёв, последнюю серию и помощь союзникам. Можно посмотреть результаты по дням и машинам." className={tab === 'overview' ? 'active' : ''} aria-pressed={tab === 'overview'} onClick={() => setTab('overview')}>Обзор</Button>
      <Button type="button" hint="Покажет статистику стрельбы, опыт, кредиты и результаты по картам." className={tab === 'metrics' ? 'active' : ''} aria-pressed={tab === 'metrics'} onClick={() => setTab('metrics')}>Показатели</Button>
      <Button type="button" hint="Покажет серии боёв и позволит сравнить две последние. Если результаты не приходят час или дольше, начинается новая сессия." className={tab === 'sessions' ? 'active' : ''} aria-pressed={tab === 'sessions'} onClick={() => setTab('sessions')}>Сессии</Button>
    </div>
    {tab === 'overview' ? children : tab === 'metrics' ? <ExtendedMetricsView snapshot={snapshot} /> : <SessionsView snapshot={snapshot} />}
  </>;
}
