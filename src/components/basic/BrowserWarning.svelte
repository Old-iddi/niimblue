<script lang="ts">
  import { printerTransports } from "$/stores/app";
  import { tr } from "$/utils/i18n";
  import MdIcon from "$/components/basic/MdIcon.svelte";
  import { browserInfo } from "$/utils/browser.svelte";
  let browserWarningDismissed = $state(false);
  let fingerprintingWarningDismissed = $state(false);
</script>

{#if !browserWarningDismissed && !printerTransports.serial && !printerTransports.bluetooth && !printerTransports.capacitorBle}
  <div class="alert alert-danger alert-dismissible" role="alert">
    <button type="button" class="btn-close" aria-label="Dismiss warning" onclick={() => browserWarningDismissed = true}></button>
    {#if browserInfo.isIOSSafari }
      <div>{$tr("browser_warning.ios_safari")}</div>
    {:else}
      <div>
        {$tr("browser_warning.lines.first")}
        <MdIcon icon="sentiment_very_dissatisfied" />
      </div>
      <div>
        {$tr("browser_warning.lines.second")}
      </div>
    {/if}
  </div>
{/if}

{#if !fingerprintingWarningDismissed && browserInfo.isAntiFingerprinting }
  <div class="alert alert-danger alert-dismissible" role="alert">
    <button type="button" class="btn-close" aria-label="Dismiss warning" onclick={() => fingerprintingWarningDismissed = true}></button>
    {$tr("browser_warning.fingerprinting")}
  </div>
{/if}

<style>
</style>
