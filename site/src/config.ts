// Every external link of the site lives here.
// Store listings, payment and donation links don't exist yet: leave them empty ("")
// and the site shows a "coming soon" state. Fill a value and the button turns into a real link.
export const links = {
  github: "https://github.com/cnexans/mochila",
  license: "https://github.com/cnexans/mochila/blob/main/LICENSE",
  lecturasSource: "https://github.com/cnexans/mochila/tree/main/lecturas",
  libretaSource: "https://github.com/cnexans/mochila/tree/main/libreta",
  lienzoSource: "https://github.com/cnexans/mochila/tree/main/lienzo",
  // Ready-to-install apps (one-time payment). Empty = "coming soon".
  store: {
    libretaMac: "",
    libretaIpad: "",
    libretaAndroid: "",
    lienzoMac: "",
    lienzoIpad: "",
    lienzoAndroid: "",
  },
  // Donations (e.g. GitHub Sponsors, Ko-fi). Empty = "coming soon".
  donate: "",
};

// TODO before deploying: canonical origin used for hreflang / OG tags, public/sitemap.xml and public/robots.txt.
// Change it when the site gets a domain. Hosting: enable gzip/brotli and long cache headers for /fonts, /img, /shots.
export const site = "https://mochila.page";
