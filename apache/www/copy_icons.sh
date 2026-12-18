#!/bin/bash
# ARTWORK
# This script assumes that You have cncf/artwork and cdfoundation/artwork cloned in ~/dev/cncf/artwork and imagemagick installed
. ./devel/all_projs.sh || exit 2
for proj in $all
do
  if ( [ "$proj" = "opencontainers" ] || [ "$proj" = "prestodb" ] || [ "$proj" = "godotengine" ] || [ "$proj" = "linux" ] || [ "$proj" = "zephyr" ] || [ "$proj" = "graphql" ] || [ "$proj" = "graphqljs" ] || [ "$proj" = "graphiql" ] || [ "$proj" = "expressgraphql" ] || [ "$proj" = "graphqlspec" ] )
  then
    continue
  fi
  icon=$proj
  mid="icon"
  dash='-'
  if [ "$icon" = "all" ]
  then
    icon="cncf"
  fi
  if [ "$icon" = "allcdf" ]
  then
    icon="cdf"
  fi
  if [ "$icon" = "intoto" ]
  then
    icon="in-toto"
  fi
  if [ "$icon" = "smi" ]
  then
    icon="servicemeshinterface"
  fi
  if [ "$icon" = "litmuschaos" ]
  then
    icon="litmus"
  fi
  if [ "$icon" = "certmanager" ]
  then
    icon="cert-manager"
  fi
  if [ "$icon" = "kubeovn" ]
  then
    icon="kube-ovn"
  fi
  if [ "$icon" = "gitops" ]
  then
    icon="opengitops"
  fi
  if [ "$icon" = "emissaryingress" ]
  then
    icon="emissary-ingress"
  fi
  if [ "$icon" = "connect" ]
  then
    icon="connect-rpc"
    mid=''
    dash=''
  fi
  if [ "$icon" = "wasmedge" ]
  then
    icon="wasm-edge-runtime"
  fi
  if [ "$icon" = "k8dash" ]
  then
    icon="skooner"
  fi
  if [ "$icon" = "ingraind" ]
  then
    icon="fonio"
  fi
  if [ "$icon" = "openmetrics" ]
  then
    icon="prometheus"
  fi
  if [ "$icon" = "inclavarecontainers" ]
  then
    icon="inclavare"
  fi
  if [ "$icon" = "kubers" ]
  then
    icon="kube-rs"
  fi
  if [ "$icon" = "hexapolicyorchestrator" ]
  then
    icon="hexa"
  fi
  if [ "$icon" = "serverlessdevs" ]
  then
    icon="serverless-devs"
  fi
  if [ "$icon" = "cdevents" ]
  then
    dash="_"
  fi
  if [ "$icon" = "screwdrivercd" ]
  then
    icon="screwdriver"
  fi
  if [ "$icon" = "inspektorgadget" ]
  then
    icon="inspektor-gadget"
  fi
  if [ "$icon" = "kubeburner" ]
  then
    icon="kube-burner"
  fi
  if [ "$icon" = "loggingoperator" ]
  then
    icon="logging-operator"
  fi
  if [ "$icon" = "krknchaos" ]
  then
    icon="krkn"
  fi
  if [ "$icon" = "bankvaults" ]
  then
    icon="bank-vaults"
  fi
  if [ "$icon" = "shipwrightcncf" ]
  then
    icon="shipwright"
  fi
  if [ "$icon" = "tratteria" ]
  then
    icon="tokenetes"
  fi
  if [ "$icon" = "runmenotebooks" ]
  then
    icon="runme"
  fi
  if [ "$icon" = "ovnkubernetes" ]
  then
    icon="ovn-kubernetes"
  fi
  if [ "$icon" = "oauth2proxy" ]
  then
    icon="oauth2-proxy"
  fi
  if [ "$icon" = "kaischeduler" ]
  then
    icon="kai-scheduler"
  fi
  if [ "$icon" = "apicurioregistry" ]
  then
    icon="apicurio-registry"
  fi
  if [ "$icon" = "confidentialcontainers" ]
  then
    icon="confidential-containers"
  fi
  if [ "$icon" = "serverlessworkflow" ]
  then
    icon="open-workflow-specification"
  fi
  if [ "$icon" = "sdc" ]
  then
    icon="schema-driven-configuration"
  fi
  if [ "$icon" = "llmd" ]
  then
    icon="llm-d"
  fi
  if [ "$icon" = "cedarpolicy" ]
  then
    icon="cedar"
  fi
  if [ "$icon" = "podmandesktop" ]
  then
    icon="podman-desktop"
  fi
  if [ "$icon" = "podmancontainertools" ]
  then
    icon="podman"
  fi
  if [ "$icon" = "hivecommons" ]
  then
    icon="hive-commons"
  fi
  if [ "$icon" = "vmapi" ]
  then
    icon="vm-api"
  fi
  if [ "$icon" = "openchoreo" ]
  then
    icon="openriti"
  fi
  if [ "$icon" = "agentsubstrate" ]
  then
    icon="agent-substrate"
  fi
  # TODO: remove when we have icons
  if ( [ "$icon" = "agentregistry" ] || [ "$icon" = "caipe" ] || [ "$icon" = "gvisor" ] || [ "$icon" = "openrl" ] || [ "$icon" = "openshell" ] || [ "$icon" = "k2s" ] || [ "$icon" = "oxia" ] || [ "$icon" = "composefs" ] || [ "$icon" = "sealer" ] || [ "$icon" = "openelb" ] || [ "$icon" = "kubevip" ] || [ "$icon" = "cnigenie" ] || [ "$icon" = "contrib" ] || [ "$icon" = "sam" ] || [ "$icon" = "azf" ] || [ "$icon" = "riff" ] || [ "$icon" = "fn" ] || [ "$icon" = "openwhisk" ] || [ "$icon" = "openfaas" ] || [ "$icon" = "cii" ] )
  then
    icon="cncf"
  fi
  icontype=`./devel/get_icon_type.sh "$proj"` || exit 1
  iconorg=`./devel/get_icon_source.sh "$proj"` || exit 4
  path=$icon
  if ( [ "$path" = "devstats" ] || [ "$path" = "cncf" ] || [ "$path" = "gitopswg" ] )
  then
    path="other/$icon"
  elif ( [ "$icon" = "hexa" ] || [ "$icon" = "pravega" ] || [ "$icon" = "xline" ] || [ "$icon" = "servicemeshperformance" ] || [ "$icon" = "keptn" ] || [ "$icon" = "devstream" ] || [ "$icon" = "curve" ] || [ "$icon" = "nocalhost" ] || [ "$icon" = "superedge" ] || [ "$icon" = "kubedl" ] || [ "$icon" = "teller" ] || [ "$icon" = "merbridge" ] || [ "$icon" = "skooner" ] || [ "$icon" = "rkt" ] || [ "$icon" = "brigade" ] || [ "$icon" = "opentracing" ] || [ "$icon" = "openservicemesh" ] || [ "$icon" = "servicemeshinterface" ] || [ "$icon" = "curiefense" ] || [ "$icon" = "krator" ] || [ "$icon" = "fonio" ] || [ "$icon" = "krustlet" ] )
  then
    path="archived/$icon"
  elif [ "$proj" = "shipwright" ]
  then
    path="former_project_logos/$icon"
  elif [ "$iconorg" = "cncf" ]
  then
    path="projects/$icon"
  fi
  if [ "$icon" = "distribution" ]
  then
    icon="cncf-distribution"
  fi
  if [ "$icon" = "skooner" ]
  then
    icon=Skooner
  fi
  if [ "$path" = "projects/notary" ]
  then
    icon="notary-project"
  fi
  if [ "$path" = "projects/kserve" ]
  then
    icon="k-serve"
  fi
  if [ "$icon" = "opa" ]
  then
    path="projects/open-policy-agent"
  fi
  if [ "$icon" = "metal3" ]
  then
    path="projects/metal3-io"
  fi
  if [ "$icon" = "piraeus" ]
  then
    path="projects/piraeus-datastore"
  fi
  if [ "$icon" = "podman" ]
  then
    path="projects/podman-container-tools"
  fi
  if [ "$icon" = "runme" ]
  then
    path="projects/runme-notebooks"
  fi
  if [ "$icon" = "servicemeshperformance" ]
  then
    magick "$HOME/dev/cncf/artwork/archived/servicemeshperformance/icon/smp-light.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 10
    cp "$HOME/dev/cncf/artwork/archived/servicemeshperformance/icon/smp-light.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 11
    continue
  elif [ "$icon" = "meshery" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/meshery/icon/meshery-logo-light.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 14
    cp "$HOME/dev/cncf/artwork/projects/meshery/icon/meshery-logo-light.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 15
    continue
  elif [ "$icon" = "wasmcloud" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/wasmcloud/icon/color/wasmcloud.icon_green.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 16
    cp "$HOME/dev/cncf/artwork/projects/wasmcloud/icon/color/wasmcloud.icon_green.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 17
    continue
  elif [ "$icon" = "k8up" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/k8up/icon/k8up-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 18
    cp "$HOME/dev/cncf/artwork/projects/k8up/icon/k8up-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 19
    continue
  elif [ "$icon" = "openclustermanagement" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/open-cluster-management/icon/color/ocm-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 20
    cp "$HOME/dev/cncf/artwork/projects/open-cluster-management/icon/color/ocm-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 21
    continue
  elif [ "$icon" = "cilium" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/cilium/icon/color/cilium_icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 22
    cp "$HOME/dev/cncf/artwork/projects/cilium/icon/color/cilium_icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 23
    continue
  elif [ "$icon" = "oras" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/oras/horizontal/color/oras-horizontal-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 26
    cp "$HOME/dev/cncf/artwork/projects/oras/horizontal/color/oras-horizontal-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 27
    continue
  elif [ "$icon" = "fabedge" ]
  then
    magick "$HOME/dev/cncf/artwork/archived/fabedge/icon/color/fabedge-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 22
    cp "$HOME/dev/cncf/artwork/archived/fabedge/icon/color/fabedge-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 23
    continue
  elif [ "$icon" = "opencost" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/Opencost_Icon_Color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/Opencost_Icon_Color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "curve" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/curve_icon_color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/curve_icon_color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "externalsecretsoperator" ]
  then
    magick "$HOME/dev/$iconorg/artwork/projects/external-secrets-operator/icon/$icontype/eso-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/projects/external-secrets-operator/icon/$icontype/eso-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "hexa" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/${icon}${dash}$mid-$icontype.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/${icon}${dash}$mid-$icontype.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "containerssh" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/containerssh-icon-light.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/containerssh-icon-light.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "kubewarden" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$proj.icon.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$proj.icon.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "zot" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/${icon}${dash}$icontype-$mid.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/${icon}${dash}$icontype-$mid.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "pyrsia" ]
  then
    magick "$HOME/dev/cdfoundation/artwork/former_project_logos/pyrsia/artwork/logo.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/cdfoundation/artwork/former_project_logos/pyrsia/artwork/logo.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "jenkinsx" ]
  then
    magick "$HOME/dev/cdfoundation/artwork/former_project_logos/jenkinsx/icon/color/jenkinsx-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 2
    cp "$HOME/dev/cdfoundation/artwork/former_project_logos/jenkinsx/icon/color/jenkinsx-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 3
    continue
  elif [ "$icon" = "aerakimesh" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/aerakimesh/icon/color/aerakimesh-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 22
    cp "$HOME/dev/cncf/artwork/projects/aerakimesh/icon/color/aerakimesh-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 23
    continue
  elif [ "$icon" = "copacetic" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/copa/Icon/Color/copa-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 24
    cp "$HOME/dev/cncf/artwork/projects/copa/Icon/Color/copa-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 25
    continue
  elif [ "$icon" = "kubeflow" ]
  then
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/kubeflow-icon.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 26
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/kubeflow-icon.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png"
    continue
  elif [ "$icon" = "kubean" ]
  then
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$icon$dash$mid-${icontype}light.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 28
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$icon$dash$mid-${icontype}light.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 29
    continue
  elif [ "$icon" = "opengemini" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/openGemini/icon/color/openGemini_icon_color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 30
    cp "$HOME/dev/cncf/artwork/projects/openGemini/icon/color/openGemini_icon_color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 31
    continue
  elif [ "$icon" = "trestlegrc" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/oscal-compass/icon/color/oscal-compass-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 32
    cp "$HOME/dev/cncf/artwork/projects/oscal-compass/icon/color/oscal-compass-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 33
    continue
  elif [ "$icon" = "kmesh" ]
  then
    cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/KMESH$dash$mid-$icontype.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 36
    magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/KMESH$dash$mid-$icontype.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 37
    continue
  elif [ "$icon" = "vscodek8stools" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/vs-code-kubernetes-tools/icon/color/kefvsc-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 38
    cp "$HOME/dev/cncf/artwork/projects/vs-code-kubernetes-tools/icon/color/kefvsc-icon-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 39
    continue
  elif [ "$icon" = "k0s" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/k0s/icon/color/k0s-logo-2025-icon.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 40
    cp "$HOME/dev/cncf/artwork/projects/k0s/icon/color/k0s-logo-2025-icon.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 41
    continue
  elif [ "$icon" = "modelpack" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/modelpack/icon/color/ModelPack_Logo_Icon_Color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 42
    cp "$HOME/dev/cncf/artwork/projects/modelpack/icon/color/ModelPack_Logo_Icon_Color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 43
    continue
  elif [ "$icon" = "kpt" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/kpt/icon/color/kpt_icon_color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 44
    cp "$HOME/dev/cncf/artwork/projects/kpt/icon/color/kpt_icon_color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 45
    continue
  elif [ "$icon" = "openeverest" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/openeverest/icon/light/openeverest-icon-light.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 46
    cp "$HOME/dev/cncf/artwork/projects/openeverest/icon/light/openeverest-icon-light.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 47
    continue
  elif [ "$icon" = "cartography" ]
  then
    magick "$HOME/dev/cncf/artwork/projects/cartography/icon/color/cartography-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 48
    cp "$HOME/dev/cncf/artwork/projects/cartography/stacked/color/cartography-stacked-color.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 49
    continue
  elif ( [ "$icon" = "kanister" ] || [ "$icon" = "kubeclipper" ] )
  then
    magick "$HOME/dev/$iconorg/artwork/$path/stacked/$icontype/$icon-stacked-$icontype.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 50
    cp "$HOME/dev/$iconorg/artwork/$path/stacked/$icontype/$icon-stacked-$icontype.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 51
    continue
  elif [ "$icon" = "lima" ]
  then
    magick "$HOME/dev/$iconorg/artwork/$path/horizontal/$icontype/$icon-horizontal-$icontype.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 52
    cp "$HOME/dev/$iconorg/artwork/$path/horizontal/$icontype/$icon-horizontal-$icontype.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 53
    continue
  fi
  # All others
  cp "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$icon$dash$mid-$icontype.svg" "/var/www/html/img/$proj-icon-color.svg" || exit 26
  # Allow fail falling back to CNCF icon
  magick "$HOME/dev/$iconorg/artwork/$path/icon/$icontype/$icon$dash$mid-$icontype.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png"
  result=$?
  if [ ! "$result" = "0" ]
  then
    echo "WARNING: $HOME/dev/$iconorg/artwork/$path/icon/$icontype/$icon$dash$mid-$icontype.svg failed, falling back to CNCF"
    magick "$HOME/dev/cncf/artwork/other/cncf/icon/color/cncf-icon-color.png" -strip -resize 80x80 "/var/www/html/img/$proj-icon-color.png" || exit 27
  fi
done

# Special cases
# Special OCI case (not a CNCF project)
if [[ $all = *"opencontainers"* ]]
then
  magick ./images/OCI.png -strip -resize 80x80 /var/www/html/img/opencontainers-icon-color.png || exit 4
  cp ./images/OCI.svg /var/www/html/img/opencontainers-icon-color.svg || exit 5
fi

# Special Presto DB case (not a CNCF project)
if [[ $all = *"prestodb"* ]]
then
  magick ./images/presto-logo-stacked.png -strip -resize 80x80 /var/www/html/img/prestodb-icon-color.png || exit 6
  cp ./images/presto-logo-stacked.svg /var/www/html/img/prestodb-icon-color.svg || exit 7
fi

# Special Godon Engine case (not a CNCF project)
if [[ $all = *"godotengine"* ]]
then
  magick ./images/godotengine-logo-stacked.png -strip -resize 80x80 /var/www/html/img/godotengine-icon-color.png || exit 8
  cp ./images/godotengine-logo-stacked.svg /var/www/html/img/godotengine-icon-color.svg || exit 9
fi

echo 'OK'
