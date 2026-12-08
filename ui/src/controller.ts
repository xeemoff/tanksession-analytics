import { asError, Bridge } from './bridge';
import { Preferences, Selection, Snapshot, SnapshotRequest, UserCommand } from './contracts';

export interface ViewState {
  phase: 'connecting' | 'loading' | 'ready' | 'error' | 'closed';
  snapshot: Snapshot | null;
  appearance?: Pick<Preferences, 'theme' | 'contrast' | 'density' | 'motion'>;
  selection: Selection;
  message: string;
}
const defaultSelection: Selection = { vehicle: '', window: 10 };
type Timer = ReturnType<typeof setTimeout>;
// A reconnect shares the host model, so an old reply must never match a new request.
const requestPrefix = 'ui-' + Date.now().toString(36) + '-';
let requestSequence = 0;
export class SnapshotController {
  state: ViewState = { phase: 'connecting', snapshot: null, selection: { ...defaultSelection }, message: '' };
  private latest = '';
  private timer: Timer | undefined;
  private disposeBridge: (() => void) | null = null;
  private disposed = false;
  private connected = false;
  private commandPending = false;

  constructor(private readonly bridge: Bridge, private readonly changed: (state: ViewState) => void,
    private readonly timeoutMs = 12000) {}

  start(): void {
    this.armTimeout();
    this.disposeBridge = this.bridge.start(snapshot => this.receive(snapshot), error => this.error(error), () => {
      if (this.disposed) return;
      this.connected = true;
      this.send(defaultSelection, { action: 'initialize' });
    });
  }
  request(selection: Selection = this.state.selection): void {
    if (this.commandPending) return;
    this.send(selection);
  }
  command(command: UserCommand): void {
    if (command.action === 'initialize' || this.commandPending || this.state.phase !== 'ready' || !this.state.snapshot?.workspace?.can_edit) return;
    this.send(this.state.selection, command);
  }
  private send(selection: Selection, command?: UserCommand): void {
    if (this.disposed || !this.connected || this.state.phase === 'closed') return;
    const id = requestPrefix + (++requestSequence);
    this.latest = id;
    this.commandPending = !!command && command.action !== 'initialize';
    this.publish({ phase: 'loading', snapshot: this.commandPending ? this.state.snapshot : null,
      appearance: command?.action === 'initialize' ? undefined : this.state.appearance, selection: { ...selection }, message: '' });
    this.armTimeout();
    const request: SnapshotRequest = { protocol: 1, request_id: id, page: 0, ...selection, ...command };
    try { this.bridge.request(request); } catch (error) { this.error(asError(error)); }
  }
  private receive(snapshot: Snapshot): void {
    if (this.disposed || this.state.phase === 'closed' || this.state.phase === 'error' || !this.latest || snapshot.request_id !== this.latest) return;
    this.clearTimeout();
    this.commandPending = false;
    const accountAvailable = snapshot.status !== 'account_unavailable';
    const preferences = accountAvailable ? snapshot.workspace?.preferences : undefined;
    const appearance = preferences && {
      theme: preferences.theme, contrast: preferences.contrast, density: preferences.density, motion: preferences.motion
    };
    this.publish({ phase: 'ready', snapshot, appearance,
      selection: accountAvailable ? snapshot.selection : { ...defaultSelection }, message: '' });
  }
  private error(error: Error): void {
    if (this.disposed || this.state.phase === 'closed') return;
    this.clearTimeout();
    this.commandPending = false;
    this.publish({ phase: 'error', snapshot: null, selection: { ...defaultSelection }, message: error.message });
  }
  private publish(state: ViewState): void { this.state = state; this.changed(state); }
  private armTimeout(): void {
    this.clearTimeout();
    this.timer = setTimeout(() => this.error(new Error('Ответ не получен вовремя. Проверьте подключение и повторите запрос.')), this.timeoutMs);
  }
  private clearTimeout(): void { if (this.timer !== undefined) clearTimeout(this.timer); this.timer = undefined; }
  close(): void {
    if (this.disposed) return;
    try { this.bridge.close(); } catch (error) { this.error(asError(error)); return; }
    this.clearTimeout();
    this.disposeBridge?.();
    this.disposeBridge = null;
    this.publish({ phase: 'closed', snapshot: null, selection: { ...defaultSelection }, message: '' });
  }
  dispose(): void {
    this.disposed = true;
    this.state = { phase: 'closed', snapshot: null, selection: { ...defaultSelection }, message: '' };
    this.clearTimeout();
    this.disposeBridge?.();
    this.disposeBridge = null;
  }
}
