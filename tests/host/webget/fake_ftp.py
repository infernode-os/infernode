"""An FTP server on 127.0.0.1 for webget_ftp_test.sh: one that serves
(a name with `cut' in it is cut off, and said to be), and one whose PASV
reply names 127.0.0.2, where a third server says that it was dialled.
Prints the two ports, then what happens."""
import socket, threading

def listen(host):
    return socket.create_server((host, 0))

def serve(c, elsewhere):
    f = c.makefile('rwb')
    def say(s):
        f.write(s.encode() + b'\r\n')
        f.flush()
    say('220 hello')
    data = None
    for line in f:
        verb, _, arg = line.decode('utf8', 'replace').rstrip().partition(' ')
        if verb == 'USER':
            say('331 password')
        elif verb == 'PASS':
            say('230 in')
        elif verb == 'TYPE':
            say('200 ok')
        elif verb == 'PASV':
            port = elsewhere
            host = '127,0,0,2'
            if not elsewhere:
                data = listen('127.0.0.1')
                port, host = data.getsockname()[1], '127,0,0,1'
            say('227 passive (%s,%d,%d)' % (host, port >> 8, port & 255))
        elif verb == 'RETR':
            if 'missing' in arg:
                say('550 no such file')
                continue
            say('150 coming')
            if data:
                d, _ = data.accept()
                d.sendall(b'a line of the file\n' * (1 if 'cut' in arg else 3))
                d.close()
            say('426 transfer aborted' if 'cut' in arg else '226 done')
        else:
            say('500 what')

def run(s, elsewhere):
    while True:
        c, _ = s.accept()
        threading.Thread(target=serve, args=(c, elsewhere), daemon=True).start()

def third(s):
    while True:
        c, _ = s.accept()
        print('DIALLED 127.0.0.2', flush=True)
        c.sendall(b'from another machine\n')
        c.close()

plain, sender, other = listen('127.0.0.1'), listen('127.0.0.1'), listen('127.0.0.2')
# Its port on 127.0.0.1, where webget dials instead, held and not listened
# at, so refused: one of the listeners here could be given the same number,
# and webget would wait at it for a file.
held = socket.socket()
held.bind(('127.0.0.1', other.getsockname()[1]))
print(plain.getsockname()[1], sender.getsockname()[1], flush=True)
threading.Thread(target=third, args=(other,), daemon=True).start()
threading.Thread(target=run, args=(sender, other.getsockname()[1]), daemon=True).start()
run(plain, 0)
