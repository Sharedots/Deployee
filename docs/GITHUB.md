# GitHub device sign-in

Create a [GitHub App](https://github.com/settings/apps/new) with **Enable Device Flow** on its registration. The app needs a unique name and a homepage URL. For a developer build, you can use your project repository URL as the homepage. Device flow does not require a callback URL. Leave **Request user authorization (OAuth) during installation** off, disable the webhook, and leave expiring user tokens enabled.

Under **Repository permissions**, grant **Contents → Read-only**. GitHub adds read-only Metadata. Leave the other repository, organization, and account permissions unset. Under install access, choose **Only on this account** for a personal test or choose the appropriate sharing setting if you administer multiple accounts. The application only uses GitHub read endpoints. [GitHub App registration](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app)

1. Install the registered app on your account or organization and select the individual repositories you want DePloyee to access. Organization approval may be required.
2. Copy the **Client ID** from the app's General settings. The App ID is a different value.
3. In DePloyee, open **Settings → Connect**, paste the client ID, and tap **Continue with GitHub**. For preconfigured builds, pass `--dart-define=GITHUB_CLIENT_ID=YOUR_CLIENT_ID`.
4. Copy the short code shown on the phone, open GitHub from DePloyee, enter the code, review the GitHub authorization prompt, and return to the app. The Android app polls at GitHub's requested interval and honors `slow_down` responses. [Device flow specification](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app)
5. In **Deploy → Your repositories**, load a page, select a repository, and select a branch. With an expiring session, DePloyee attempts to refresh the access token using its encrypted refresh token. [Token renewal](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)

An OAuth App client ID also works for public account data when Device Flow is enabled. For authorized private repositories, use the scoped GitHub App installation described above. DePloyee does not request the broad OAuth `repo` scope.

**Sign out** removes the local access and refresh tokens. To revoke access at GitHub, remove the corresponding authorization or app installation from GitHub account settings. Saved website artifacts remain in DePloyee until the project is deleted.
