Utils : module {
	PATH : con "/dis/xenith/util.dis";

	stderr : ref Sys->FD;

	Arg : adt {
		arg0 : string;
		av : list of string;
		p : string;
	};

	PNPROC, PNGROUP : con iota;

	init : fn(mods : ref Dat->Mods);
	arginit : fn(av : list of string) : ref Arg;
	argopt : fn(p : ref Arg) : int;
	argf : fn(p : ref Arg) : string;
	min : fn(a : int, b : int) : int;
	max : fn(a : int, b : int) : int;
	abs : fn(x : int) : int;
	error : fn(s : string);
	warning : fn(md : ref Dat->Mntdir, t : string);
	# warnings held while an Edit runs (on), written in order once its
	# changes are in (off): written at once, one went into +Errors in
	# the middle of the Edit's own changes to it
	holdwarnings : fn(on : int);
	# the calling proc's warnings held too (the edit thread's)
	holdalso : fn();
	errorwinforwin : fn(w : ref Windowm->Window) : ref Windowm->Window;
	debuginit : fn();
	debug : fn(s : string);
	memdebug : fn(s : string);
	postnote : fn(t : int, this : int, pid : int, note : string) : int;
	exec: fn(c: string, args : list of string):string;
	getuser : fn() : string;
	gethome : fn(user : string) : string;
	access : fn(s : string) : int;
	# a file that may never end, or never answer: its stat gives no
	# size (a device's file, a server's stream, a host FIFO), or a pipe
	isstream : fn(d : Sys->Dir) : int;
	Streamwait : con 1000;		# ms a stream is read for at most
	Streammax : con 4*1024*1024;	# bytes a window loads from a stream at most
	Streamread : con 256*1024;	# bytes read from one in a bounded read at most (Edit X reads one into every window)
	# path (or fd, open on it) read by a proc of its own until its end,
	# ms milliseconds or max bytes, whichever is first: the proc killed
	# then, as a read of a stream may never return. err says if it was
	# cut short or failed; the bytes are what came
	readlimited : fn(path : string, fd : ref Sys->FD, ms : int, max : int) : (array of byte, string);
	# a proc killed, if it is there
	killproc : fn(pid : int);
	isalnum : fn(c : int) : int;
	savemouse : fn(w : ref Windowm->Window);
	restoremouse : fn(w : ref Windowm->Window);
	clearmouse : fn();
	rgetc : fn(r : string, n : int) : int;
	tgetc : fn(t : ref Textm->Text, n : int) : int;
	reverse : fn(l : list of string) : list of string;
	stralloc : fn(n : int) : ref Dat->Astring;
	strfree :fn(s : ref Dat->Astring);
	strchr : fn(s : string, c : int) : int;
	strrchr: fn(s : string, c : int) : int;
	strncmp : fn(s, t : string, n : int) : int;
	getenv : fn(s : string) : string;
	setenv : fn(s, t : string);
	stob : fn(s : string, n : int) : array of byte;
	btos : fn(b : array of byte, s : ref Dat->Astring);
	findbl : fn(s : string, n : int) : (string, int);
	skipbl : fn(s : string, n : int) : (string, int);
	newwindow : fn(t : ref Textm->Text) : ref Windowm->Window;
	getexc: fn(): string;
	readexc : fn() : (int, string, string);
};