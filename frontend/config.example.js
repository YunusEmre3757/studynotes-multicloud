// Copy to config.js for local testing. In CI, config.js is generated from Terraform outputs.
// None of these values are secrets: they are public identifiers.
window.APP_CONFIG = {
  apiBase: "https://<function-app>.azurewebsites.net",
  clientId: "<entra-app-client-id>",
  tenantId: "<entra-tenant-id>",
  apiScope: "api://<entra-app-client-id>/access_as_user",
  gaId: "G-XXXXXXXXXX",
};
