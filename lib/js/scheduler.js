// Prioritized Task Scheduling (put into dom.js): scheduler.postTask(),
// scheduler.yield(), TaskController and TaskSignal.
//
// A queue for each priority and one for each signal whose priority may
// change, its tasks in the order they came; what runs next is the first
// of the highest priority, a yield's going on before a task of its own.

const PRIORITIES = ['user-blocking', 'user-visible', 'background'];
const priorityof = (v, what) => {
	v = str(v);
	if (!PRIORITIES.includes(v))
		throw new TypeError(`${what}: The provided value '${v}' is not a valid enum value of type TaskPriority.`);
	return v;
};

class TaskPriorityChangeEvent extends Event {
	#was;
	constructor(type, init) {
		if (arguments.length < 2)
			throw new TypeError(`Failed to construct 'TaskPriorityChangeEvent': 2 arguments required, but only ${arguments.length} present.`);
		super(type, init);
		if (init === null || init === undefined || init.previousPriority === undefined)
			throw new TypeError("Failed to construct 'TaskPriorityChangeEvent': Failed to read the 'previousPriority' property from 'TaskPriorityChangeEventInit': Required member is undefined.");
		this.#was = priorityof(init.previousPriority, "Failed to construct 'TaskPriorityChangeEvent': Failed to read the 'previousPriority' property from 'TaskPriorityChangeEventInit'");
	}
	get previousPriority() { return this.#was; }
}

let tasksignal;	// a new one, of a priority
class TaskSignal extends AbortSignal {
	#priority;
	#changing = false;
	#of = null;	// the signal its priority follows
	#deps = new Set();
	static {
		tasksignal = (p) => { const s = new TaskSignal(KEY); s.#priority = p; return s; };
	}
	get priority() { return this.#priority; }
	_setpriority(p) {
		if (this.#changing)
			throw domerr('NotAllowedError', "Failed to execute 'setPriority' on 'TaskController': Cannot change priority when a prioritychange event is in progress.");
		if (p === this.#priority)
			return;
		this.#changing = true;
		try {
			for (const s of [this, ...this.#deps]) {
				const was = s.#priority;
				s.#priority = p;
				fire(s, 'prioritychange', {previousPriority: was}, TaskPriorityChangeEvent);
			}
		} finally {
			this.#changing = false;
		}
	}
	get _fixed() { return this.#of === null && this._derived; }
	static any(signals, init = undefined) {
		opneeds('any', 'TaskSignal', 1, arguments.length);
		if (!isobj(signals) || typeof signals[Symbol.iterator] !== 'function')
			throw new TypeError("Failed to execute 'any' on 'TaskSignal': The provided value cannot be converted to a sequence.");
		const l = Array.from(signals, (x) => {
			if (!(x instanceof AbortSignal))
				throw new TypeError("Failed to execute 'any' on 'TaskSignal': Failed to convert value to 'AbortSignal'.");
			return x;
		});
		const given = init === undefined || init === null ? undefined : init.priority, s = tasksignal('user-visible');
		if (given instanceof TaskSignal) {
			const of = given.#of || given;
			s.#priority = given.#priority;
			if (!given._fixed) {
				s.#of = of;
				of.#deps.add(s);
			}
		} else if (given !== undefined)
			s.#priority = priorityof(given, "Failed to execute 'any' on 'TaskSignal': Failed to read the 'priority' property from 'TaskSignalAnyInit'");
		hidden(s, {_derived: true});
		return signalof(l, s);
	}
}
handlerprops(TaskSignal.prototype, ['prioritychange']);
class TaskController extends AbortController {
	constructor(init = undefined) {
		super();
		const p = init === undefined || init === null || init.priority === undefined ? 'user-visible' : priorityof(init.priority, "Failed to construct 'TaskController': Failed to read the 'priority' property from 'TaskControllerInit'");
		this._signal = tasksignal(p);
	}
	setPriority(priority) {
		opneeds('setPriority', 'TaskController', 1, arguments.length);
		strictly(this, TaskController);
		this._signal._setpriority(priorityof(priority, "Failed to execute 'setPriority' on 'TaskController'"));
	}
}

const TASKQUEUES = new Map();	// a priority or a signal -> [tasks, goings-on]
let taskorder = 0;
let tasknow = null;	// {signal, priority}: of the task that is running, for yield
function taskput(key, on, f) {
	let q = TASKQUEUES.get(key);
	if (!q)
		TASKQUEUES.set(key, q = [[], []]);
	const t = {n: ++taskorder, f, gone: false};
	q[on ? 1 : 0].push(t);
	queuetask(taskrun);
	return t;
}
function taskrun() {
	let best = null, rank = Infinity, n = 0;
	for (const [key, q] of TASKQUEUES) {
		const p = 2 * PRIORITIES.indexOf(typeof key === 'string' ? key : key.priority);
		q.forEach((l, on) => {
			while (l.length && l[0].gone)
				l.shift();
			const r = p + 1 - on;
			if (l.length && (r < rank || r === rank && l[0].n < n))
				(best = l, rank = r, n = l[0].n);
		});
		if (!q[0].length && !q[1].length)
			TASKQUEUES.delete(key);
	}
	if (best)
		best.shift().f();
}
// f run as a task under state s: what yields in it, or in what waits for it, goes on as it does
function taskunder(s, f) {
	tasknow = s;
	queuetask(() => { if (tasknow === s) tasknow = null; });
	f();
}

class Scheduler {
	constructor(key) { if (key !== KEY) throw illegal(); }
	async postTask(callback, options = undefined) {
		opneeds('postTask', 'Scheduler', 1, arguments.length);
		strictly(this, Scheduler);
		if (typeof callback !== 'function')
			throw new TypeError("Failed to execute 'postTask' on 'Scheduler': parameter 1 is not of type 'Function'.");
		const o = options === undefined || options === null ? {} : options, what = "Failed to execute 'postTask' on 'Scheduler': Failed to read the ";
		const delay = o.delay === undefined ? 0 : Math.trunc(+o.delay), given = o.priority === undefined ? null : priorityof(o.priority, what + "'priority' property from 'SchedulerPostTaskOptions'"), signal = o.signal;
		if (!(delay >= 0 && delay <= Number.MAX_SAFE_INTEGER))
			throw new TypeError(what + "'delay' property from 'SchedulerPostTaskOptions': Value is outside the 'unsigned long long' value range.");
		if (signal !== undefined && !(signal instanceof AbortSignal))
			throw new TypeError(what + "'signal' property from 'SchedulerPostTaskOptions': Failed to convert value to 'AbortSignal'.");
		if (signal && signal.aborted)
			throw signal.reason;
		const key = given || (signal instanceof TaskSignal ? signal : 'user-visible');
		return new Promise((done, fail) => {
			let t = null, over = false;
			const put = () => {
				t = taskput(key, false, () => {
					taskunder({key, signal: signal || null}, () => {
						try {	// (given up as it runs, it has failed)
							done(callback());
						} catch (e) {
							fail(e);
						}
						over = true;
					});
				});
			};
			if (signal)
				onabort(signal, () => { if (!over) { (over = true, t && (t.gone = true)); fail(signal.reason); } });
			delay ? settimer(() => over || put(), delay, [], false) : put();
		});
	}
	async yield() {
		strictly(this, Scheduler);
		const s = tasknow || {key: 'user-visible', signal: null}, {key, signal} = s;
		if (signal && signal.aborted)
			throw signal.reason;
		return new Promise((done, fail) => {
			let over = false;
			const t = taskput(key, true, () => { over = true; taskunder(s, done); });
			if (signal)
				onabort(signal, () => { if (!over) { (over = true, t.gone = true); fail(signal.reason); } });
		});
	}
}
defineProperty(Scheduler.prototype.yield, 'length', {value: 0, configurable: true});
for (const [C, n] of [[TaskPriorityChangeEvent, 2], [TaskSignal, 0], [TaskController, 0], [Scheduler, 0]])
	strict(C, n);
defineProperty(Scheduler.prototype.postTask, 'length', {value: 1, configurable: true});
const scheduler = new Scheduler(KEY);
globals({TaskPriorityChangeEvent, TaskSignal, TaskController, Scheduler, scheduler});
