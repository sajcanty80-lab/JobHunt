The current job market is difficult for everyone, employers and employees alike, especially for entry-level positions. The last place you want to spend your holiday is sifting through hundreds of job listings, only to find them stale or realize you're unqualified. The job search can take an incredible amount of time and be a waste of it as well, and at its core, it is inefficient. To fix this, I built an automation tool anyone can use. The workflow is simple: download the ZIP, extract, and run. 



After dealing with the job search for a while now, I wanted a way to automate it or make the search at least more efficient. Honestly, it's not the applying aspect that is inefficient; it is the actual job search. So I set out to fix it. My first problem with automating something like this is that it requires scraping and parsing thousands of pages from LinkedIn, Handshake, Glassdoor, USAJOBS, and many other websites. The problem with many of these job listing websites is their integrity. In many cases, listings could be false, fake, or even malicious phishing meant to steal your information; and, to make matters worse, almost every one of these websites uses rate limiters to block scrapers or parsers. My first concern was information gathering: how was I going to scrape websites that implement tools ot prevent it? The slow answer is to use code to call the website, parse it, and, when it hits the rate limit, start again; however, this is too slow. The root cause of rate limiting is that a single client reaches its allowed request threshold; servers often use something called a sliding window to track requests, and once you hit the threshold, you are rejected. So, technically, I could implement multiple computers to parse correctly because the requests would come from different clients. Therefore, the rate limiting would be negligible, but I didn't have enough hardware, so I used a third party that follows this exact format instead. Apify. Apify has an embedded Apify and a free plan that does exactly what I was hoping for: use multiple clients to bypass an application's rate limiting, avoid the request threshold, and freely parse and scrape a website. With this, the first part of my plan was done; I just needed to find now a way to efficiently and cost-effectively scrape the correct websites. 



To find the solution, I needed to segment the problem correctly; the core problem with many of these job listing websites is integrity, competition, and quality. And so I created a simple equation meant to provide a number 0 - 100 to mechancial and quantatviely score each website: Score = 100 * Gate * (C + I + Q)/3. C, I, and Q represent the metrics I am trying to quantify: integrity, competition, and quality. I quantified each variable by defining it, conducting basic research, and using a sample of real listings from each website (3 to 32 per site) to find the best fit; for example, competition (C) is 1 minus the share of listings with Easy Apply. Integrity = I is the share of listings that posted their real, named employer, purposefully avoiding staffing agencies, "confidential" companies and duplicate listings. Quality = Q is the share of listings that have readable requirements, are under 4 months old and have a full description (at least 300 characters). The metrics in parentheses were added together and then averaged. The Gate variable is simple: a pass-or-fail gate. Each job listing must have readable requirements. Hence, the automation system knows to pass or fail the user based on those requirements, so they are a must; the page must be readable without logging in, which ensures privacy from personal accounts and allows automation with no human intervention. Finally, listings must be less than 4 months old to ensure they don't go stale on the website. So Gate takes all of these requirements, pulls a large sample of listings from each website, and if 80% of listings from a specific website meet the readability requirements, then that is a pass; if not, they fail. The same applies to the 4-month windows: 80% of listings must maintain that window, and scraping without a sign-in was a must. If any of these requirements or metrics fail, then Gate = 0, and the entire equation equals 0; if all three pass, the Gate equals 1. Finally, multiplying by 100 turns the score into a 0-100 score. For example, here are the actual numbers for the Glassdoor equation. 



Glassdoor

C = 0.312

I = 1.000

Q = 0.938

Score = 75.0



Using this equation and Apify automation, I ran it across multiple websites to find the top five-scoring websites. The outcome was this:



1. USAJOBS = 100.0
2. LinkedIn = 95.2
3. Handshake = 83.3
4. Glassdoor = 75.0
5. Dice = 60.4



Now that the best websites would be chosen mechanically, the next part was the actual automation workflow, and how we can automate something that requires so much personal preference and information. So I built a 2 simple additions, adding your resume and a questionaire in the beginning of the program in Powershell meant to give the script mroe directon while searching, the resume is checked by fixed rules (no AI) to ensure it is a resume, and then based off it's resume it can hep direct and determine fitting jobs, next I added the questionanre which provides multiple metricvs for the user to pick from or add there own dataset, for example commute is one of them, they can choose from one of the many multipel choice optiosn or they can choose custom and create their own dataset. Other labels include title, pay range, and whether remote work is allowed.



This is how a run starts, first the resume check and then your own Apify key:

![Resume check and Apify key](screenshots/01-resume-check-and-apify-key.png)

The keys are saved encrypted, only for your Windows user:

![Keys saved encrypted](screenshots/02-keys-saved-encrypted.png)

Then the questions: where you live, the commute, the pay and how new the postings have to be:

![The questions](screenshots/04-zip-commute-pay-posted.png)



Furthermore, the title field has a built-in feature that uses AI to check the resume and provide a list of titles that best match it. If you allow it, the AI also checks the data of the jobs about to be listed. It reads each posting and your resume (without your name, email, phone numbers and links), points at the requirement, workplace and pay lines, and says yes or no to each requirement: does your resume show it or not? A line only counts if it is in the posting word for word, lines about what you will be doing in the job are ignored, and the fixed rules still do all of the math, so the AI is only a checker.



You pick if the AI is used for either step:

![AI consent](screenshots/03-claude-consent-two-steps.png)

Then the job titles, matched to O*NET, and a cost check before anything is searched:

![Titles and cost check](screenshots/05-titles-onet-cost-check.png)



Now, once again, I am concerned with finding what is considered the best job. What matches best so I made a second mathamtical quanaticave equation for this using the metrics and a second added chance equation, it looks like this: Job Score = 0.5 * Chance + 0.2 * Pay + 0.15 * Path + 0.15 * Commute. The numbers being multiplied against the variables Path, Commute, and Chance are how heavily each metric is weighted; for example, as you can see, the chance of you actually getting the job, at least the equation for it, is weighted at half the entire Job Score. In contrast, commute and path are weighted equally at the lowest, at 15 percent. The metrics are based on other data; for example, the Pay metric provides a graded score of 0-100: Pay = the percent of people in the jobs you picked, in your state, who earn less than this job (BLS data). Commute is a simple mathamtical calcuation: Commute = 100 * (1 - Weekly Drive/Weekly Limit). For exmaple fi your max commute is 45 minutes, you are onside 5 days a week your max driving limit is 225 minutes a week, you then divide the current jobs commute, lets say 19,5 days a week onside, is 95 mintes week commuting, 95 divided by teh maximum driving limit is 42 percent of the limit used, so Commute = 100 - 42 = 58. Remote jobs score 100. Next was the Path variable; this was a diffcult variable to truly qauantify, in fact, it is still probablty not; so instead of skills, Path uses O*NET, the US Department of Labor's job list, which names the 20 jobs most related to each job. Path = 100 if the job is your goal job, 80 if it is in the goal's top 5 related jobs, 60 if top 10, 40 if top 20, and 20 if it is not related. If you skip the goal, Path = 50. The goal you type is matched to an O*NET job you pick from a list, so no AI is used for Path. The final equation I implemented, used later but also in a previous equation, is the Chance equation. It goes liek this: Chance = 100 * 0.5^(Days Posted/39) * 0.5^(Required Item Missing)* Years Curve. 100 makes the output a score out of 100. Days is a variable meant to show the number of days the job was listed, while 39 is the typical number of days a US employer takes to fill a job (SHRM). Adding 0.5 shows that after 39 days, half the odds are gone, and after 78 days, three-quarters are gone. It's simply an equation meant to show a curve: today = 1, 20 days  = 0.70, and 39 days = 0.5, and so forth. Required Item Missing is the number of required items in the posting, like a degree, license, certification, clearance or a kind of experience, that your resume doesn't show. once aagin another simple equation meant ot show a curve, 0 missing =  * 1, 1 missing = * 0.5, and 2 missing = * 0.25, and so on. In-progress certifications or other items are not considered missing. If a job requires something you can't have yet, like an active clearance, Chance = 0. The years curve is meant to show the gap in experience you may or may not have quantified; this is a fixed curve: 0 years short = 100%, 1 = 80%, 2 = 60%, 3 = 40%, 4 = 25%, and 5 or more = 15%. Months count too, so a job asking for 6 months is asking for half a year. This shows the rapid drop in chance as the experience gap increases. These are not fixed numbers; they are my best attempt to quantify these variables and reduce bias during the program. This ensures safe AI use and helps prevent the AI from overstepping its boundaries and providing biased or false information or numbers by keeping the code and process mechanical and quantitative.



All of the equations in one table:

![The equations](screenshots/JobHunt-Equations.png)



Finally, is the ending, you have just finsiehd running the program, it did all that we jsut talked about in about 7 minutes of searching on hundreds of listings (647 in my last run), and so it creates a folder on your computer claled the Job Hunt, then creates a Md file called Job Hunt with the date and time as a timestamp, then in the file it creates a chart the chart provies the title of the job, the Job Score, the Chance Score, the Commute, the Pay, when it was posted, number of requriments met and overall reqruiemtns, Path score, and a link to the job posting. The chart will show only job listings that meet this threshold: Chance above 60, Score above 50, and at least half of the required items met. Preferred items are shown next to the required ones, but they don't change the score. With this, you should be able to apply to jobs that give you the best possible chance to succeed, while spending time on other things instead of staring at a screen for hours as I did.



And this is the search itself, going through every site one after another:

![The search](screenshots/06-search.png)



I also wanted to give a quick disclaimer: the code here is completely written by AI coding tools; the direction, workflow, and everything else were mine; however, please let me know if there are any issues or problems or optimizations you think would be better to add that would be much appreciated. I am more than happy to learn more ways to make this a better-optimized and more accurate version of itself. 



Thank you to everyone who stayed and read the entire thing. I had fun implementing and using this, and I hope it helps many people save time and find the best job they deserve. 



