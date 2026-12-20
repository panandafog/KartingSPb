# Archived roadmap

Use [GitHub Issues](https://github.com/panandafog/KartingSPb/issues) to track bugs, feature requests, and research. The notes below are retained for context.

## Driver profiles and search

See [#12](https://github.com/panandafog/KartingSPb/issues/12) for missing Activity Box profiles in race results.

## More tracks and venues

Start with Primo Karting. Find out which timing system it uses and what data is available for live timing, race archives, lap times, and driver profiles. Check whether an existing adapter covers those feeds and which features could be supported if only part of the data is available. Use the same questions when evaluating other venues.

### Primo live timing

1. Compare the iOS board with the Apex board during an active session. Check entry midway through a race, lap counts and times, changes in order, the race clock, and the transition after the finish. Collect a report via **Now → … → Debug → Copy debug info** after enabling **Show debug options**.
2. Verify the driver card against Apex. Check whether Primo publishes individual sectors and pit stops and whether member IDs open the right profiles. Use the observed response to extend supported fields or improve the empty states.
3. Check how a finished live session appears in the personal history and public archive. Add a link from the board to the results once there is a reliable shared session ID or a match supported by multiple independent fields.
4. Evaluate multi-driver lap comparisons and the kart performance analysis once comparable session results are available.

## Kart performance and driver skill

Explore whether the available lap data can distinguish kart performance from differences in driver skill. Start with comparisons between drivers who have raced multiple karts in comparable conditions. See whether a per-driver baseline changes the rankings compared with the current best and average lap times. Check how much overlap and how many comparable runs are needed before the estimate is useful.
