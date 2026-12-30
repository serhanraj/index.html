# Society app

Residents post problems, the owner gives work to workers, the committee posts notices and votes, and everyone sees progress and spending. People log in with Google.

- `index.html`: the app
- `privacy.html`: what is stored and who sees it; keep it true when the app changes
- `config.js`: the Supabase project address and public key
- `setup.sql`: the database and its access rules
- `tests/rules.sql`: checks the rules on a throwaway Postgres, never on the real database

## Setup

1. **Database.** Create a free project at [supabase.com](https://supabase.com). Open SQL Editor, paste all of `setup.sql` and run it once.
2. **Google login.**
   - In Supabase, open Authentication > Providers > Google and copy the callback URL.
   - In [Google Cloud Console](https://console.cloud.google.com/auth/clients), create an OAuth client of type "Web application" and add that callback URL as an authorised redirect URI.
   - Paste the client ID and client secret into Supabase, then turn Google on. Keep the secret out of this repository.
   - Publish the Google app (Audience > Publish app), otherwise only test users can log in.
3. **App address.** In Supabase, open Authentication > URL Configuration. Set both Site URL and a Redirect URL to `https://hungerpoint.store/society/`.
4. **Connect.** Put the project URL and the publishable (or anon) key into `config.js`. Never use the secret or `service_role` key.
5. **Log in first.** The first person to log in becomes the owner, so do this before sharing the link.

## Good to know

- A free Supabase project pauses after a week without use. Open it from the Supabase dashboard to start it again.
- The free plan holds 500 MB. Photos are shrunk before they are saved.
- People in the same flat share one identity: one vote, and any of them can confirm a fix.
