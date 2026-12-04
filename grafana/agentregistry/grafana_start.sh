#!/bin/bash
cd /usr/share/grafana.agentregistry
grafana-server -config /etc/grafana.agentregistry/grafana.ini cfg:default.paths.data=/var/lib/grafana.agentregistry 1>/var/log/grafana.agentregistry.log 2>&1
