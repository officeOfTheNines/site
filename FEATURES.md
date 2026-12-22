# Members site: what it does

A plain summary of what members and admins can do on the site today. It leaves out layout, colours and
database details (see README.md for those). Kept up to date with every change.

## The clubs

- One site, www.thenines.club, serves three private dining clubs (site.thenines.club forwards there). Each has its own copy of the pages, in its own language:
  - **The Nines** (English): www.thenines.club
  - **Dîner des Ronds** (French): www.thenines.club/lesronds/
  - **The WONs** (English): www.thenines.club/wons/
- One person has one login and one profile, and can belong to several clubs. Members of more than one
  club get a club switch in the top bar.
- Clubs can be **partners**. Partner clubs share restaurant recommendations, and nothing else: no
  directory, dinners or photos.
- Each club also has a **public dinner map** (for example map.thenines.club), separate from this site and
  open to anyone.

## Signing in and privacy

- Sign in with Google, with an email and password, or with a link sent by email.
- Anyone can create an account, but it only opens a club's members area when its email is confirmed
  **and** is on that club's member list. Admins add people to the list.
- The database enforces this, so hiding a button is never what protects data.
- Members choose whether other members see their email, mobile and home address. Admins of the club always
  see them.
- Photos of people, dinner photos and menus are private to the club's members, and shown through links
  that expire.

## Members' pages (top bar: Home, Members, Map, Dinners, My profile)

### Home

- **Next dinner**: the date, the restaurant (or "to be announced") and the brigadiers, with an
  **Attending / Not attending** reply. A reply can be changed within an hour of the first answer, while
  replies are open. After that, members contact the club.
- **Vote**: on the night of a dinner, attendees get a Vote box. See "Dinner ratings and the vote" below.
- **Shortcut tiles**:
  - a small map of the club's city with its dinners, which opens the map;
  - **Members**: how many members are listed, with the faces of the three members with the most recos;
  - **Dinners**: the current season and how many dinners it has had, with a random medal winner.
- **Recent activity**: new recommendations and comments, in four views: the current club, Partners
  (partner clubs), All, and Following (members you follow).
- **My activity**: your own recommendations and comments.
- A round **+** button to add a recommendation.

### Members (directory)

- A card per listed member: photo, name, bio, occupation, other clubs, brigadier group (co-brigadier,
  godfather or godson), and contact details only if that member chose to show them.
- Search by name, occupation or other clubs.
- "Former member" and "Foreign member" labels where they apply.

### Map (Recos | Dinners)

One full-screen map with two views, switched at the bottom left.

**Recos**: restaurants that members recommend.
- Add a reco with **+** (or a long press on the map, on a computer): find the restaurant by name or paste
  a Google Maps link, write up to 300 characters, and choose who can see it: **Only me**, **My club**,
  **Partners** or **All clubs**.
- Edit or delete your own recos. If a restaurant is already on the map, the new reco joins it.
- **Support reco**: say you have been too, with when, an optional note, tags and a photo.
- **Trend**: each restaurant's score, worked out from the recos and supports you are allowed to see.
- Filters: which clubs' recos to show, and which members.
- Tap a name to see that member's recos, and **Follow** them.

**Dinners**: the club's own dinners, one pin per restaurant, coloured by score.
- Scores: **Overall** (weighted the club's own way), plus Plate, Bottles and Atmosphere. A club can rename
  these (The WONs say "Drinks"), and some clubs have extra scores such as Value for money.
- **Season winners** have a gold ring and badge.
- A dinner's card shows:
  - the season, date and brigadiers, then the scores;
  - **Directions** (Google Maps, by public transport) and **View menu**;
  - who attended, and the dinner's photos;
  - earlier dinners at the same restaurant.
- On a laptop the card opens in a panel on the right. On a phone it slides up from the bottom.
- **Menus** open in a pop-up. On phones they fit the screen width, with pinch, double-tap and − / + zoom.
- **Photos**: tap a thumbnail for full screen, then swipe or use the arrows.
- **Brigadiers** see a **+ square** after the photos of their own dinners (from the day of the dinner) to
  add, caption and reorder photos. They can delete only the photos they added.
- Admins see the same **+ square** on every past dinner, and a small icon that opens the dinner's
  dashboard.
- **Find me** shows where you are, only when you tap it, and never stores it.

### Dinners (seasons)

- Every dinner of the club, one section per season (newest first).
- The scores, with gold, silver and bronze medals for each season's top three.
- Sort a season by any score. Tap a dinner to open it on the map.

### My profile

- Photo (resized, and stripped of camera and location data), name, mobile, bio, occupation, other clubs,
  home address.
- Show or hide your email, mobile and address, separately for each club.
- Default visibility for your new recos.

## Dinner ratings and the vote

- **Who votes**: members of the club who replied Attending, except the dinner's brigadiers (a club can let
  its brigadiers vote: The WONs do).
- **On the night**: an admin opens voting. Each voter scores every criterion, confirms, and gets a **vote
  number** that only their phone keeps ("Show my vote number"). The vote is anonymous and final. Nobody,
  admins included, can see who gave which scores.
- **Final ratings**: an admin saves the club's final ratings, normally the averages of the votes, with one
  tap from the dinner dashboard. Admins can also type them in, for example from paper votes or for past
  dinners.
- The **Overall** is always worked out from the final ratings with the club's own weighting, never typed
  in.

## For club admins

- **Manage dinners**:
  - plan dinners (date, restaurant or "to be announced", brigadier group);
  - open or close replies and set a deadline;
  - see and force replies, and export them as CSV;
  - record who attended a past dinner;
  - manage photos.
- **Dinner dashboard** (one dinner on one screen):
  - reply counts (Attending, Not attending, No answer, Not voted yet), with a copyable list of emails for
    attendees who haven't voted;
  - voting: open, close, reopen, see the votes by number only, add a vote for someone who couldn't vote,
    or delete one;
  - final ratings, with a warning when they don't match the votes;
  - details;
  - **Menu**: upload, view, replace or remove (a PDF or a photo);
  - photos.
- **Manage members**:
  - add a member (access and directory card in one step);
  - remove access or remove from the club;
  - hide or show cards, change emails;
  - mark foreign members;
  - manage brigadier groups.
- In **Members**, an admin can tap a name to edit that member's card.

## Not on the site (yet)

- Public pages beyond a simple home page (logo, one line, Member area). The old Google Site is at
  old.thenines.club.
- Sending emails to members: the site never sends emails. Admins copy addresses when needed.
- Guests: only members are in the app.
