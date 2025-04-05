(this file is a work-in-progress)

# owncast-admin-middleware

This program has several perl requirements:
```
Mojolicious
File::Slurper
TOML
Mojo::JSON      (?)
Mojo::UserAgent (?)
MIME::Base64    (?)
```
(? = I don't know if they're bundled with mojolicious, or core (MIME::Base64))

This program uses toml files to determine 'users' and thier passwords as well as the routes that this program is allowed to poke.  Users can be assigned a 'role', and each route can be assigned many roles.  If user role and route role matches, the request is then made to owncast as if the user used the admin usernamed and password.  View the respective TOML files for more details.

the admin file should just be a text file with the admin password.

