# Pratyush Skillpreneur — Multi-page Website

## Pages
- `index.html` — Home
- `about.html` — About, vision, mission and learning approach
- `verticals.html` — Business verticals
- `courses.html` — Course portfolio
- `packages.html` — Learning packages
- `referral.html` — Referral model
- `projects.html` — Project marketplace
- `lms.html` — LMS overview
- `career.html` — Certification and career development
- `roadmap.html` — 90-day roadmap and performance targets
- `faq.html` — Frequently asked questions
- `contact.html` — Contact and enquiry

## Publish with GitHub Pages
1. Download and extract this ZIP.
2. Open your existing GitHub repository.
3. Back up your current files first.
4. Upload all files from this folder to the repository root (keep `index.html` at root).
5. Commit changes. GitHub Pages should deploy the updated site automatically if Actions/Pages is configured.

## Important notes
- The original wine/white theme, gradients, image styles, common header/footer, login/enrol modals and JavaScript are retained.
- Images use external Unsplash URLs and therefore need an internet connection.
- Login, enrolment, and enquiry UI elements in the source are demonstration interfaces; they still need a secure backend/CRM integration before collecting real user data.
- This is a static multi-page HTML build. All pages share the same embedded CSS and JavaScript so it can be hosted directly on GitHub Pages.


CONTACT FORM EMAIL INTEGRATION (REQUIRED BEFORE GOING LIVE)
1. Create a free account at https://formspree.io/ and verify the email address where you want to receive enquiries.
2. In Formspree, create a new form and copy its endpoint. It looks like https://formspree.io/f/xxxxxxxx.
3. Open contact.html and find YOUR_FORMSPREE_FORM_ID in the form action URL.
4. Replace YOUR_FORMSPREE_FORM_ID with the ID from your Formspree endpoint (keep the https://formspree.io/f/ part).
5. Save and upload the updated files to the same GitHub Pages repository/folder, then commit the changes.
6. Test the live Contact page using a real test submission. Check your inbox and spam folder; Formspree may ask you to confirm/activate the form first.

The contact form is now configured to POST submissions to Formspree, but it WILL NOT deliver messages until you replace the placeholder with your own Formspree form ID and verify your email. Do not publish API secrets or private keys in frontend HTML.
