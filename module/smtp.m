# smtp protocol independent access to an email server (with TLS/STARTTLS & AUTH PLAIN).
 
Smtp : module
{
	PATH : con "/dis/lib/smtp.dis";

	TLS_NONE:     con 0;
	TLS_STARTTLS: con 1;
	TLS_IMPLICIT: con 2;
 
	# all functions return status (-ve when error)

	# open a plain connection with the email server
	# requires the email server's name or address or nil if a default server is to be used
	# returns (status, error string)
	open: fn(server : string) : (int, string);

	# open a connection with optional TLS (TLS_NONE, TLS_STARTTLS on 587, TLS_IMPLICIT on 465)
	# and optional AUTH PLAIN credentials (pass nil/"" to skip AUTH)
	open_tls: fn(server, host : string, tlsmode : int, user, pass : string) : (int, string);

	# send mail - returns (status, error string)
	sendmail: fn(fromwho: string, 
		     towho: list of string, 
		     cc : list of string, 
		     msg: list of string) : (int, string);

	# close the connection - returns (status, error string)
	close: fn() : (int, string);
};
