# Search engines

https://viberes.app is registered in two search consoles:

| Console | How it is registered |
| --- | --- |
| Google Search Console | Domain property, verified by a `google-site-verification` TXT record in the domain's DNS zone |
| Bing Webmaster Tools | Imported from Google Search Console, sitemap submitted by hand |

Keep the TXT record: Google checks it again from time to time, and the property
loses its verification when the record is gone. Keep the account that verified
the property and Bing's access to Search Console as well: Google removes access
once no verified owner is left, and Bing keeps checking the import against
Search Console.

## Resubmit the sitemap

Both consoles read https://viberes.app/sitemap.xml again on their own, and
`robots.txt` points to it. Resubmit it after a deploy that adds, removes or
renames a page:

1. Update [`website/sitemap.xml`](../website/sitemap.xml), deploy the site
   ([how](../website/README.md#hosting)) and check that the live sitemap lists
   the new addresses.
2. Google Search Console: open the property, then Sitemaps, enter
   `https://viberes.app/sitemap.xml` and press Submit.
3. Bing Webmaster Tools: select the site, then Sitemaps, press Submit sitemap,
   enter the same address and press Submit.

Neither console needs a script on the site, and the site measures no visitors.
