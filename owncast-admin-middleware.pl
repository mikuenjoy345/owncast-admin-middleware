#!/usr/bin/env perl
use Mojolicious::Lite -signatures;
use Mojo::UserAgent;
use Mojo::JSON 'decode_json';
use TOML qw(from_toml);
use File::Slurper 'read_binary';
use MIME::Base64 qw(encode_base64 decode_base64);
#use Carp::Always;

BEGIN {
	my $death_string = '';
	for (qw(ADMIN_FILE USER_FILE ROUTE_FILE MODE OWNCAST_HOSTNAME OWNCAST_PORT)) {
		exists $ENV{ 'OAM_' . $_ }
			or $death_string .= "Missing environment varible: OAM_$_\n";
	}
	die $death_string if $death_string;

	for (qw(OAM_ADMIN_FILE OAM_USER_FILE OAM_ROUTE_FILE)) {
		-r $ENV{ $_ }
			or $death_string .= "$_ ($ENV{ $_ }): not readable";
	}
	die $death_string if $death_string;

	 unless ($ENV{OAM_MODE} eq 'both' or $ENV{OAM_MODE} eq 'users' or $ENV{OAM_MODE} eq 'passwords') {
		die "OAM_MODE: must be `both', `users', or `passwords'"
	}

	# debug 1, "something of note";
	if (exists $ENV{ OAM_VERBOSITY }) {
		*debug = sub :prototype($$) { say $_[1] if ($ENV{ OAM_VERBOSITY } >= $_[0])}
	}
	else {
		*debug = sub :prototype($$) {};
	}
}

## no critic prototype

my $routes_toml = from_toml(read_binary($ENV{ OAM_ROUTE_FILE }));

app->hook(before_server_start => sub ($server, $app) {
	debug 1, 'server (re)started';
	if (exists $ENV{ OAM_USERS_TO_STREAM_KEYS } and $ENV{ OAM_USERS_TO_STREAM_KEYS } == 1) {
		my $users_toml = from_toml(read_binary($ENV{ OAM_USER_FILE }));
		my $users = $users_toml->{users};
		my ($keys,$ok) = get_streamKeys();
		$ok or die "failed to get stream keys at start/restart; error with owncast";
		my $post_to_owncast = 0;
		# check to see if user passwords are still the same
		for my $user (keys %{$users}) {
			for my $key (@$keys) {
				next unless $key->{comment} eq $ENV{ OAM_STREAMKEY_PREFIX } . $user;
				unless ($key->{key} eq $users->{$user}->[1]) {$post_to_owncast = 1; goto POST_TO_OWNCAST};
				$users->{$user}->[2] = 'checked'; # note that we've seen this user
			}
		}

		# make sure ALL users were checked (eg, new user to file, wasn't seen before)
		for my $user (keys %{$users}) {
			unless ($users->{$user}->[2]) {
				$post_to_owncast = 1;
				goto POST_TO_OWNCAST;
				last;
			}
		}

		# make sure to check for removed users
		my @oam_comments = grep {((substr $_->{comment}, 0, length $ENV{ OAM_STREAMKEY_PREFIX }) eq $ENV{ OAM_STREAMKEY_PREFIX })} @$keys;
		# ^ keep only OAM inserted keys
		for (@oam_comments) {
			$_ = substr $_->{comment}, length $ENV{ OAM_STREAMKEY_PREFIX };
		}
		@oam_comments = sort @oam_comments;
		my @users = sort keys %{$users};

		# compare arrays
		if (@oam_comments != @users) {
			$post_to_owncast = 1;
		}
		else {
			for (my $i = 0; $i < @oam_comments ; $i++) {
				if ($oam_comments[$i] ne $users[$i]) {
					$post_to_owncast = 1;
					last;
				}
			}
		}

		POST_TO_OWNCAST:
		if ($post_to_owncast == 1) {
			debug 1, 'users file has changed, updating OAM keys on owncast';
			my @keys = grep {! ((substr $_->{comment}, 0, length $ENV{ OAM_STREAMKEY_PREFIX }) eq $ENV{ OAM_STREAMKEY_PREFIX })} @$keys;
			# ^ filter OAM inserted keys from array
			for my $user (sort keys %{ $users }) {
				push @keys, {key => $users->{$user}->[1], comment => $ENV{ OAM_STREAMKEY_PREFIX } . $user};
			}
			my ($body,$ok) = post_streamKeys(\@keys);
			$ok or die "failed to post stream keys at start/restart; error with owncast: $body";
		}
	}
});

helper try_auth => sub ($c, @args) {
	my $basic = $c->req->headers->header('Authorization');
	substr($basic, 0, 6, '');
	$basic = decode_base64($basic);
	my @auth = split ':', $basic, 2;
	debug 2, "User: $auth[0]";
	debug 3, "Pass: $auth[1]";
	my $ip = $c->tx->remote_address;
	my $route = $c->req->url->path;

	my $users_toml = from_toml(read_binary($ENV{ OAM_USER_FILE }));

	my $users_auth = sub ($user, $pass) {
		if (exists $users_toml->{users}->{ $user } and $users_toml->{users}->{ $user }->[1] eq $pass) {
			debug 2, "user exists, and password matches";
			debug 2, "checking if admin";
			my $role = $users_toml->{users}->{ $user }->[0];
			if ($role eq 'admin') {
				debug 2, "is admin";
				debug 1, "connection from '$ip' as $auth[0] (admin)";
				debug 1, "poking $route";
				return 1; # bypasses route checking
			}
			if (exists $routes_toml->{ $c->req->url->path }) {
				debug 2, "the route user is accessing is in the route toml";
				for my $access (@{ $routes_toml->{$c->req->url->path }} ) {
					if ($access eq $role) {
						debug 2, "user IS allowed to access this";
						debug 1, "connection from '$ip' as $auth[0]";
						debug 2, "poking $route";
						return 1;
					}
				}
			}
		}
		debug 2, "user or route ( $route ) is incorrect";
		return 0;
	};

	my $password_auth = sub ($user, $pass) {
		return 0 unless ($users_toml->{passwords_username}->{username} eq $user);
		debug 2, "iterating over passwords";
		for my $password (keys %{ $users_toml->{passwords} }) {
			if ($password eq $pass) {
				debug 2, "checking if admin";
				my $role = $users_toml->{passwords}->{$pass};
				if ($role eq 'admin') {
					debug 2, "is admin";
					debug 1, "connection from '$ip' as $auth[0] (admin via password)";
					debug 1, "poking $route";
					return 1;
				}
				debug 2, "the route password is accessing is in the route toml";
				for my $access (@{ $routes_toml->{$c->req->url->path }} ) {
					if ($access eq $role) {
						debug 2, "password IS allowed to access this";
						debug 1, "connection from '$ip' as $auth[0] (password only)";
						debug 2, "poking $route";
						return 1;
					}
				}
			}
		}
		my $route = $c->req->url->path;
		debug 2, "password or route ( $route ) is incorrect";
		return 0;
	};

	if ($ENV{ OAM_MODE } eq 'both') {
		return ($users_auth->($auth[0], $auth[1]) or $password_auth->($auth[0], $auth[1]));
	}
	elsif ($ENV{ OAM_MODE } eq 'users') {
		return $users_auth->($auth[0], $auth[1]);
	}
	elsif ($ENV{ OAM_MODE } eq 'passwords') {
		return $password_auth->($auth[0], $auth[1]);
	}
	return 0;
};

get '/' => sub ($c) {
	$c->render(template => 'index');
};

under sub ($c) { # this applies to all routes below, indicated by bareword methods
	$c->try_auth or $c->render( chonk_out(403) ) and return 0;
	debug 2, "request: " . $c->req->url;
	return 1;
};

get '/oam/api/streamkeys' => sub ($c) {
	my ($keys,$ok) = get_streamKeys();
	if (! $ok) {
		return $c->render(chonk_out(500));
	}

	$c->render(json => {streamKeys => $keys});
};

post '/oam/api/streamkeys/append' => sub ($c) {
	my $body = decode_json($c->req->body);
	debug 2, 'checking for body and that body is an ARRAY';
	($body and ref $body eq 'ARRAY') or return $c->render(chonk_out(400));

	my ($keys,$ok) = get_streamKeys();
	if (! $ok) {
		return $c->render(chonk_out(500));
	}

	for my $e (@{ $body }) {
		push @{ $keys }, {key => (keys %$e)[0], comment => (values %$e)[0]}
	}
	($body,$ok) = post_streamKeys($keys);
	if (! $ok) {
		return $c->render(chonk_out(500));
	}
	$c->render(json => $body);
};

post '/oam/api/streamkeys/delete' => sub ($c) {
	my $body = decode_json($c->req->body);
	debug 2, 'checking for body and that body is an ARRAY';
	($body and ref $body eq 'ARRAY') or return $c->render(chonk_out(400));

	my ($keys,$ok) = get_streamKeys();
	if (! $ok) {
		return $c->render(chonk_out(500));
	}

	for my $del (@$body) {
		if (ref $del eq 'HASH') {
			debug 2, 'ERROR: hash where string should be in user input';
			return $c->render(chonk_out(400));
		}
		my $i = 0;
		for my $key (@$keys) {
			if ($del eq $key->{key}) {
				splice @$keys, $i, 1;
				next;
			}
			$i++;
		}
	}
	($body,$ok) = post_streamKeys($keys);
	if (! $ok) {
		return $c->render(chonk_out(500));
	}
	$c->render(json => $body);
};

any '*' => sub ($c) { # catch all
	my $basic = owncast_admin_pass() || die "admin pass not readable or something funky is happening, idk, lol your problem now";

	my $ua = Mojo::UserAgent->new;
	my $new_tx = $ua->build_tx(
		$c->req->method => 
		$ENV{ OAM_OWNCAST_HOSTNAME }.':'.$ENV{ OAM_OWNCAST_PORT }.$c->req->url->path =>
			{authorization => "Basic $basic", 
				"user-agent" => 'owncast-admin-middleware' 
			} =>
		$c->req->body
	);
	$new_tx = $ua->start($new_tx);
	debug 2, "Poked owncast, it's response: " . $new_tx->res->code;
	debug 3, $new_tx->res->body;
	my $body = decode_json($new_tx->res->body);
	if (ref $body eq 'HASH') {
		$body->{oam_message} = "ok";
		$body->{oam_status} = 200;
	}
	$c->render(json => $body, status => $new_tx->res->code);
};

sub owncast_admin_pass {
	debug 2, "Getting admin password";
	exists $ENV{ OAM_ADMIN_FILE }
		and -r $ENV{ OAM_ADMIN_FILE }
		or return 0;
	open my $fh, '<', $ENV{ OAM_ADMIN_FILE };
	my @pass = <$fh>;
	close $fh;
	chomp $pass[0];
	debug 2, "got it, encoding...";
	return encode_base64("admin:$pass[0]", '');
}

sub get_streamKeys {
	my $ua = Mojo::UserAgent->new;
	my $basic = owncast_admin_pass() || die "admin pass not readable or something funky is happening, idk, lol your problem now";
	my $new_tx = $ua->build_tx(
		'GET' => $ENV{ OAM_OWNCAST_HOSTNAME }.':'.$ENV{ OAM_OWNCAST_PORT }.'/api/admin/serverconfig' =>
		{authorization => "Basic $basic", "user-agent" => 'owncast-admin-middleware' });
	$new_tx = $ua->start($new_tx);
	debug 2, "Poked owncast, it's response: " . $new_tx->res->code;
	my $code = $new_tx->res->code;
	$code =~ m/2\d\d/ or return (undef, 0);
	debug 2, $new_tx->res->body;
	my $body = decode_json($new_tx->res->body);
	return ([@{ $body->{streamKeys} }],1);
}

sub post_streamKeys ( $keys ) {
	my $ua = Mojo::UserAgent->new;
	my $basic = owncast_admin_pass() || die "admin pass not readable or something funky is happening, idk, lol your problem now";
	my $new_tx = $ua->build_tx(
		'POST' => $ENV{ OAM_OWNCAST_HOSTNAME }.':'.$ENV{ OAM_OWNCAST_PORT }.'/api/admin/config/streamkeys' =>
		{authorization => "Basic $basic", "user-agent" => 'owncast-admin-middleware' } => json => {value => $keys} );
	$new_tx = $ua->start($new_tx);
	debug 2, "Poked owncast, it's response: " . $new_tx->res->code;
	my $code = $new_tx->res->code;
	$code =~ m/2\d\d/ or return (undef,0);
	debug 2, $new_tx->res->body;
	my $body = decode_json($new_tx->res->body);
	return ($body,1);
}

sub chonk_out ($code) {
	my %codes = (
		400 => 'bad request',
		403 => 'forbidden',
		500 => 'internal server error',
	);
	return json =>
		{oam_message => $codes{$code}, oam_status => $code, server => 'owncast-admin-middleware'},  # make it apparent owncast didn't return an error
		status => $code;
}

app->start;

__DATA__

@@ index.html.ep
% layout 'default';
% title 'Go away!';
<h1>You're not supposed to be here!  Get lost!!</h1>
<p><code>curl --json '{"your":"shit"}' -u user:pass --basic http://owncast.your.domain/</code></p>

@@ layouts/default.html.ep
<!DOCTYPE html>
<html>
  <head><title><%= title %></title></head>
  <body><%= content %></body>
</html>
