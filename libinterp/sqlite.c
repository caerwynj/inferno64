#include "lib9.h"
#include "kernel.h"
#include <isa.h>
#include "interp.h"
#include "runt.h"
#include "pool.h"
#include "raise.h"
#include "sqlitemod.h"
#include "sqlite3.h"

typedef struct XConn XConn;
typedef struct XStmt XStmt;

static Type*	TSqlite_Conn;
static Type*	TSqlite_Stmt;

static uchar Connmap[] = Sqlite_Conn_map;
static uchar Stmtmap[] = Sqlite_Stmt_map;

struct XConn
{
	Sqlite_Conn	x;
	sqlite3		*db;
};

struct XStmt
{
	Sqlite_Stmt	x;
	sqlite3_stmt	*stmt;
};

static char exBadConn[] = "bad connection";
static char exBadStmt[] = "bad statement";

void
sqlitemodinit(void)
{
	TSqlite_Conn = dtype(freeheap, sizeof(XConn), Connmap, sizeof(Connmap));
	TSqlite_Stmt = dtype(freeheap, sizeof(XStmt), Stmtmap, sizeof(Stmtmap));

	builtinmod("$Sqlite", Sqlitemodtab, Sqlitemodlen);
}

/*
 * Inferno namespace VFS helpers called by sqlite3.c under SQLITE_OS_INFERNO.
 * Every k* syscall runs with release()/acquire() around it so emu's Dis VM
 * lock is released while blocking on 9P / Styx / kernel I/O.
 */
int
inf_open(const char *path, int omode, int create, int excl)
{
	int fd;

	release();
	if(create){
		if(excl){
			Dir *d = kdirstat((char*)path);
			if(d != nil){
				free(d);
				acquire();
				return -2; /* EEXIST */
			}
			fd = kcreate((char*)path, omode, 0666);
		}else{
			fd = kopen((char*)path, omode);
			if(fd < 0)
				fd = kcreate((char*)path, omode, 0666);
		}
	}else{
		fd = kopen((char*)path, omode);
	}
	acquire();
	return fd;
}

int
inf_close(int fd)
{
	int r;
	release();
	r = kclose(fd);
	acquire();
	return r;
}

int
inf_read(int fd, void *buf, int n)
{
	int r;
	release();
	r = kread(fd, buf, n);
	acquire();
	return r;
}

int
inf_write(int fd, const void *buf, int n)
{
	int r;
	release();
	r = kwrite(fd, (void*)buf, n);
	acquire();
	return r;
}

int
inf_pread(int fd, void *buf, int n, vlong off)
{
	int r;
	release();
	r = kpread(fd, buf, n, off);
	acquire();
	return r;
}

int
inf_pwrite(int fd, const void *buf, int n, vlong off)
{
	int r;
	release();
	r = kpwrite(fd, (void*)buf, n, off);
	acquire();
	return r;
}

int
inf_stat_info(const char *path, vlong *size, uvlong *ino, ulong *dev, ulong *mtime, int *isdir)
{
	Dir *d;
	release();
	d = kdirstat((char*)path);
	acquire();
	if(d == nil)
		return -1;
	*size = d->length;
	*ino = d->qid.path;
	*dev = (ulong)d->type ^ ((ulong)d->dev << 8);
	*mtime = d->mtime;
	*isdir = (d->mode & DMDIR) ? 1 : 0;
	free(d);
	return 0;
}

int
inf_fstat_info(int fd, vlong *size, uvlong *ino, ulong *dev, ulong *mtime, int *isdir)
{
	Dir *d;
	release();
	d = kdirfstat(fd);
	acquire();
	if(d == nil)
		return -1;
	*size = d->length;
	*ino = d->qid.path;
	*dev = (ulong)d->type ^ ((ulong)d->dev << 8);
	*mtime = d->mtime;
	*isdir = (d->mode & DMDIR) ? 1 : 0;
	free(d);
	return 0;
}

int
inf_access(const char *path)
{
	Dir *d;
	release();
	d = kdirstat((char*)path);
	acquire();
	if(d == nil)
		return -1;
	free(d);
	return 0;
}

int
inf_getcwd(char *buf, int n)
{
	int fd;
	char *p;
	release();
	fd = kopen(".", OREAD);
	p = nil;
	if(fd >= 0){
		p = kfd2path(fd);
		kclose(fd);
	}
	acquire();
	if(p == nil){
		if(n > 1){
			buf[0] = '/';
			buf[1] = '\0';
		}
		return 0;
	}
	strecpy(buf, buf + n, p);
	free(p);
	return 0;
}

int
inf_ftruncate(int fd, vlong sz)
{
	Dir d;
	int r;
	nulldir(&d);
	d.length = sz;
	release();
	r = kdirfwstat(fd, &d);
	acquire();
	return r < 0 ? -1 : 0;
}

int
inf_unlink(const char *path)
{
	int r;
	release();
	r = kremove((char*)path);
	acquire();
	return r < 0 ? -1 : 0;
}

int
inf_mkdir(const char *path)
{
	int fd;
	release();
	fd = kcreate((char*)path, OREAD, DMDIR | 0755);
	if(fd >= 0)
		kclose(fd);
	acquire();
	return fd < 0 ? -1 : 0;
}

void
Sqlite_open(void *fp)
{
	F_Sqlite_open *f;
	Heap *h;
	XConn *conn;
	void *r;
	int rc;
	char *path;
	sqlite3 *db;

	f = fp;
	r = f->ret->t0;
	f->ret->t0 = H;
	destroy(r);

	path = strdup(string2c(f->file));
	//release();
	rc = sqlite3_open(path, &db);
	//acquire();
	free(path);
	if(rc != 0) {
		f->ret->t0 = H;
		f->ret->t1 = rc;
		return;
	}
	h = heap(TSqlite_Conn);
	conn = H2D(XConn*, h);
	conn->db = db;

	f->ret->t0 = (Sqlite_Conn*) conn;
	f->ret->t1 = rc;
}

void
Sqlite_close(void *fp)
{
	F_Sqlite_close *f;
	XConn *conn;
	sqlite3 *db;

	f = fp;
	conn = checktype(f->conn, TSqlite_Conn, exBadConn, 0);
	db = conn->db;
	conn->db = H;
	*f->ret = sqlite3_close_v2(db);
}

void
Sqlite_bind_big(void *fp)
{
	F_Sqlite_bind_big *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_bind_int64(stmt->stmt, f->n, f->v);
}


void
Sqlite_bind_int(void *fp)
{
	F_Sqlite_bind_int *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_bind_int(stmt->stmt, f->n, f->v);
}

void
Sqlite_bind_real(void *fp)
{
	F_Sqlite_bind_real *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_bind_double(stmt->stmt, f->n, f->v);
}

void
Sqlite_bind_text(void *fp)
{
	F_Sqlite_bind_text *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_bind_text(stmt->stmt, f->n, string2c(f->v), -1, SQLITE_TRANSIENT);
}

void
Sqlite_column_big(void *fp)
{
	F_Sqlite_column_big *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_int64(stmt->stmt, f->col);
}

void
Sqlite_column_int(void *fp)
{
	F_Sqlite_column_int *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_int(stmt->stmt, f->col);
}

void
Sqlite_column_real(void *fp)
{
	F_Sqlite_column_real *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_double(stmt->stmt, f->col);
}

void
Sqlite_column_text(void *fp)
{
	F_Sqlite_column_text *f;
	XStmt *stmt;
	char *text;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	text = (char*)sqlite3_column_text(stmt->stmt, f->col);
	if(text == nil)
		*f->ret = H;
	else
		*f->ret = c2string(text, strlen(text));
}

void
Sqlite_column_blob(void *fp)
{
	F_Sqlite_column_blob *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_blob(stmt->stmt, f->col);
	// TODO; copy to Array
}

void
Sqlite_column_bytes(void *fp)
{
	F_Sqlite_column_bytes *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_bytes(stmt->stmt, f->col);
}

void
Sqlite_column_count(void *fp)
{
	F_Sqlite_column_count *f;
	XStmt *stmt;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	*f->ret = sqlite3_column_count(stmt->stmt);
}

void
Sqlite_finalize(void *fp)
{
	F_Sqlite_finalize *f;
	XStmt *stmt;
	sqlite3_stmt *st;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	st = stmt->stmt;
	stmt->stmt = H;
	*f->ret = sqlite3_finalize(st);
}

void
Sqlite_step(void *fp)
{
	F_Sqlite_step *f;
	XStmt *stmt;
	int rc;

	f = fp;
	stmt = checktype(f->stmt, TSqlite_Stmt, exBadStmt, 0);
	//release();
	rc = sqlite3_step(stmt->stmt);
	//acquire();
	*f->ret = rc;
}

void
Sqlite_prepare(void *fp)
{
	F_Sqlite_prepare *f;
	Heap *h;
	void *r;
	XStmt *stmt;
	XConn *conn;
	int rc;
	char *sql;
	sqlite3_stmt *sql3stmt;

	f = fp;
	r = f->ret->t0;
	f->ret->t0 = H;
	destroy(r);

	conn = checktype(f->db, TSqlite_Conn, exBadConn, 0);
	sql = strdup(string2c(f->sql));

	//release();
	rc = sqlite3_prepare_v2(conn->db, sql, -1, &sql3stmt, NULL);
	//acquire();
	free(sql);
	if(rc != 0) {
		f->ret->t0 = H;
		f->ret->t1 = rc;
		return;
	}
	h = heap(TSqlite_Stmt);
	stmt = H2D(XStmt*, h);
	stmt->stmt = sql3stmt;

	f->ret->t0 = (Sqlite_Stmt*) stmt;
	f->ret->t1 = rc;
}

