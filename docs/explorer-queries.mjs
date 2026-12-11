// The pinned base guest provides BusyBox find/stat/ps. stat without -L
// measures each symlink itself, rather than counting BusyBox once per applet.
export const binTop = `find /bin -maxdepth 1 \\( -type f -o -type l \\) -exec stat -c '%n\t%F\t%s' {} + | cut -c6- | moon-sql --json --tsv -c name,kind,bytes "SELECT name, kind, bytes FROM stdin ORDER BY bytes DESC, name ASC LIMIT 10"`;

export const processes = `ps -o pid,user,stat,args | moon-sql --json --header -c pid,user,stat,cmd "SELECT pid, user, stat, cmd FROM stdin ORDER BY pid ASC"`;
