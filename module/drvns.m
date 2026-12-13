#
# A hardware driver's name space (drvns(2), #1437): the device it
# drives, the files it feeds, and nothing else.
#
Drvns: module
{
	PATH:	con "/dis/lib/drvns.dis";

	# Make the calling process's name space the driver's for the USB
	# device named name ("ep3.0"): /usb is that device's endpoints
	# alone, /dis the modules it loads, and each of sinks the file of
	# that name, bound where the driver names it. Its descriptors are
	# cut to the console's three, its environment emptied, and its
	# devices given up. Returns nil, or why it could not be done, with
	# the name space then in no state to run a driver in.
	usb:	fn(name: string, sinks: list of string): string;
};
