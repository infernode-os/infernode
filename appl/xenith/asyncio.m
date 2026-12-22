Asyncio: module {
	PATH: con "/dis/xenith/asyncio.dis";

	init: fn(mods: ref Dat->Mods);

	# Async operation messages sent to casync channel
	AsyncMsg: adt {
		pick {
			Chunk =>
				opid: int;      # Operation ID
				data: string;   # Chunk of data read
				offset: int;    # Position in file
			Progress =>
				opid: int;
				current: int;   # Bytes processed so far
				total: int;     # Total bytes (0 if unknown)
			Complete =>
				opid: int;
				nbytes: int;    # Total bytes read
				nrunes: int;    # Total runes (characters)
				err: string;    # nil on success
			Error =>
				opid: int;
				err: string;
		TextData =>
				opid: int;      # Operation ID
				winid: int;     # Window ID for the text
				path: string;   # File path
				q0: int;        # Insert position (start of file content)
				data: string;   # Chunk of text data
				offset: int;    # Rune offset within file (cumulative)
				err: string;    # nil on success
				nbytes: int;    # bytes of the file read, this chunk's included
		TextComplete =>
				opid: int;      # Operation ID
				winid: int;     # Window ID for the text
				path: string;   # File path
				nbytes: int;    # Total bytes read
				nrunes: int;    # Total runes read
				err: string;    # nil on success
		DirEntry =>
				opid: int;      # Operation ID
				winid: int;     # Window ID
				name: string;   # Entry name (with trailing / for dirs)
				isdir: int;     # 1 if directory
		DirComplete =>
				opid: int;      # Operation ID
				winid: int;     # Window ID
				path: string;   # Directory path
				nentries: int;  # Total entries read
				err: string;    # nil on success
		SaveProgress =>
				opid: int;      # Operation ID
				winid: int;     # Window ID
				written: int;   # Bytes written so far
				total: int;     # Total bytes to write
		SaveComplete =>
				opid: int;      # Operation ID
				winid: int;     # Window ID
				path: string;   # File path
				nbytes: int;    # Total bytes written
				mtime: int;     # New mtime after save
				err: string;    # nil on success
		}
	};

	# Async operation handle for cancellation
	AsyncOp: adt {
		opid: int;
		ctl: chan of int;   # Send 1 to cancel
		path: string;
		active: int;
		winid: int;         # Window ID (for image ops)
		# a text load's progress, kept by the receiver of its chunks
		q0: int;            # where the file goes in the text
		nbytes: int;        # bytes of the file put in
		nrunes: int;        # and the runes they made
		# a text load of a file whose stat gives no size (length 0: a
		# device's file, a server's stream) may never reach its end
		stream: int;
		pid: int;           # a text load's reader, killed when cancelled
		# a stream's file, kept open from the load's open to loadrest's
		# last read: opened again, a pipe has hung up, and what a device
		# or server gave the first open is gone
		fd: ref Sys->FD;
	};

	# Start async file read - returns operation handle
	asyncload: fn(path: string, q0: int): ref AsyncOp;

	# Start async text file load - returns operation handle
	asyncloadtext: fn(path: string, q0: int, winid: int): ref AsyncOp;

	# The same for a file that may never end, open on fd (AsyncOp.stream)
	asyncloadstream: fn(fd: ref Sys->FD, path: string, q0: int, winid: int): ref AsyncOp;

	# Start async directory listing - returns operation handle
	asyncloaddir: fn(path: string, winid: int): ref AsyncOp;

	# Start async file save - returns operation handle
	# Reads from buffer positions q0..q1 and writes to path
	# write data to path in the background; data is the caller's copy
	# of the text, taken before (a Buffer is not to be read from another
	# process while the window edits it)
	asyncsavefile: fn(path: string, winid: int, data: array of byte): ref AsyncOp;

	# The same to a file that may never answer: its writer killed when
	# cancelled
	asyncsavestream: fn(path: string, winid: int, data: array of byte): ref AsyncOp;

	# Cancel an async operation
	asynccancel: fn(op: ref AsyncOp);

	# Check if operation is still active
	asyncactive: fn(op: ref AsyncOp): int;

	# Note: Results are sent to dat->casync channel
};
