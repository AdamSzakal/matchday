<img width="2400" height="1900" alt="matchday-collage" src="https://github.com/user-attachments/assets/0125eb61-c45c-41d0-a571-a7f60dae24ac" />

# Matchday

A macOS menu bar app with fixtures, results and live scores for the football, ice hockey and rugby teams and leagues you follow, and for motorsport: F1, MotoGP, WEC, WRC, IndyCar and NASCAR.

During a live game, the menu bar shows the score:

<img src="docs/menu-bar.png" alt="Hull 1–1 Liverpool, with a block in each team's color" height="26">

| Upcoming | Results | Fantasy | Settings |
|---|---|---|---|
| <img src="docs/matches.png" alt="Live and upcoming matches" width="200"> | <img src="docs/results.png" alt="Results for followed teams and a league" width="200"> | <img src="docs/fantasy.png" alt="A fantasy team's points while two of its clubs play" width="200"> | <img src="docs/settings.png" alt="Followed teams and leagues, and what the menu bar shows" width="200"> |

## Install

Needs macOS 12 or later, on Apple silicon or Intel.

1. Download `Matchday-app.zip` from the [latest release](https://github.com/AdamSzakal/matchday/releases/latest) and unzip it.
2. Move Matchday to Applications and open it.
3. The app isn't notarized by Apple, so macOS blocks it the first time. On macOS 15 or later, go to System Settings → Privacy & Security and click Open Anyway. On older versions, right-click the app and choose Open.

Click Choose teams, then pick a sport and a league to find the teams you want to follow.

### Build it yourself

You don't need Xcode, only Apple's free Command Line Tools. The script offers to install them if they are missing.

```
git clone https://github.com/AdamSzakal/matchday.git
bash matchday/build.sh
```

This builds the app, installs it in Applications and opens it. Run it again after changing the code. Your teams and settings are kept.

## What it does

- **Menu bar:** shows the live score in place of the icon, in the teams' colors. Choose in Settings (the gear at the bottom) whether it has their logos, their names or both. On matchdays it shows the next kick-off instead, on a faint background, and the final score stays up for 15 minutes.
- **Upcoming and Results:** cover every competition your teams play in, with scorers for live games. The menu at the top shows one team or league only. Click a match or race to open its page on ESPN, superettan.se, shl.se, world.rugby, thescore.com, motogp.com, fiawec.com or Wikipedia. Svenska Cupen matches have no page.
- **Tables:** switch Results from Matches to Table to see the standings, with your teams highlighted. Without a team or league chosen, you get the tables of all leagues your teams play in.
- **Cups:** follow the big national ones as you would a league, like Svenska Cupen, the FA Cup, Copa del Rey and DFB-Pokal.
- **Junior tournaments:** the World Juniors in ice hockey, and football's U19 and U21 Euros and U17 and U20 World Cups.
- **Whole leagues:** choose "Whole league" under "Add teams or a league" in Settings. Its matches get one line each, below those of your teams. The bell turns its notifications off and on. The menu bar shows its matches only while the bell is on, or if you follow no teams.
- **Motorsport:** choose Motorsport under "Add teams or a league" in Settings to follow a series. You get its races, sprints and qualifying with the first three, the days of each rally, and the standings under Table. There is no live timing: a race stays under Upcoming until it is over, and its result is looked for every 15 minutes. The bell is for the start of races and sprints, and for the results.
- **Fantasy:** add your team in Fantasy Premier League, Allsvenskan Fantasy or Eliteserien Fantasy in Settings, with the link to its Points page. You don't have to log in. The Fantasy page then shows your points live, who is still to play, the standings in your private leagues, and the next deadline with your doubtful players first. Matches show the points of your players under the scorers. You get a notification when one of them scores or assists, unless the goal is announced already, and a day and an hour before the deadline.
- **Notifications:** kick-off, goals (tries in rugby) and full time, with the team's crest or both teams'. Each can be turned off in Settings. A goal scored while the Mac slept or the app was closed is announced once it is back, if the match is still on.
- **Updates:** the app looks for a new release on GitHub every hour. When there is one it tells you, and the Update button installs it and restarts the app. Versions 1.0 and 1.0.1 can't do this, so replace those by hand.
- **Several live games at once:** they take turns in the menu bar, eight seconds each, starting with the team at the top of your list. A goal jumps the queue, and a right click goes to the next game. The dots beside the score show which game you see.

## Good to know

- Data comes from ESPN's public feed, which includes the NHL and rugby. What ESPN lacks comes from the feeds behind superettan.se (Superettan and Svenska Cupen for men and women), shl.se (SHL), world.rugby (Nations Championship and Nations Cup), thescore.com (World Juniors), motogp.com and fiawec.com (WEC). They need no account or key, but they are undocumented, so they could change or stop without notice.
- For the clubs in Allsvenskan and Superettan, friendlies and Allsvenskan matches come from ESPN. `codesByESPNID` in `Sources/Superettan.swift` links a club in the two feeds; a club missing there only gets its Superettan and cup matches.
- The Nations Championship and Nations Cup are played every other year, next in 2028. Their matches come without try scorers.
- Rugby shows the half instead of the minute, as ESPN's match clock doesn't run. The Super League (England) isn't in the feed.
- Fantasy data comes from the games' own sites, which are undocumented too. Changes to your team are private until the deadline, so until then you see last gameweek's squad. Bonus points and automatic substitutions count once the site has added them.
- Private leagues with up to 20 teams are counted live. Larger ones show your rank as the site last counted it. Head-to-head leagues don't show.
- To go easy on the feeds, a league without notifications is checked every other minute while the app is closed, and a feed that asks for fewer requests is left alone for a while.
- Six rugby competitions have no current table in the feed: Top 14, NPC, Major League Rugby, URBA Top 14, the Rugby Championship and, until its 2027 pools are out, the World Cup.
- Svenska Cupen's matches show up once superettan.se's feed has them, which can be well after the season has started.
- The World Juniors come without goal scorers.
- MotoGP's feed sometimes turns apps away for a while. The app keeps trying, and the races show up once it answers.
- The WEC's results are those of the Hypercar class.
- The WRC comes from Wikipedia, as wrc.com turns away apps. It has dates but no times, and the result shows up when somebody has written it down.
- Race results go back to the start of last month. F1's races have the sponsors' names, as in ESPN's feed.
- "TBC" means the league has set the date but not the kick-off time.
- To add a league, add a line to `LeagueGroup.all` in `Sources/Models.swift`.
- To uninstall, turn off "Open at login", quit the app and delete it from Applications.

## License

[MIT](LICENSE). Team names and crests belong to their clubs and leagues.
