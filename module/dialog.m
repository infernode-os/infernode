Dialog: module
{
	PATH:		con "/dis/lib/dialog.dis";
	init:		fn(): string;

	prompt:		fn(ctxt: ref Draw->Context, parent: ref Draw->Image, ico, title, msg: string,
				dflt: int, labs: list of string): int;
	notice:		fn(ctxt: ref Draw->Context, t: ref Tk->Toplevel, ico, title, msg: string);
	ask:		fn(ctxt: ref Draw->Context, t: ref Tk->Toplevel, ico, msg: string,
				entry: int, labs: list of string): chan of string;
	answer:		fn(t: ref Tk->Toplevel, a: string): (int, string);
	getstring:	fn(ctxt: ref Draw->Context, parent: ref Draw->Image, msg: string): string;
};
