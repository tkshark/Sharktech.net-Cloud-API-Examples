#!/bin/bash

############################################################################################################################
#This script was created to demonstrate a basic connection to sharktech cloud api 
#Before running make shure your machine has jq and curl installs as the script uses thouse applications to connect. 
#There are avaliable in most distro via the packagemanger yum install jq curl , apt install jq curl etc.
#Version 1.0
##############################################################Settings######################################################

#############################################Connection Setting#############################################################
project=""
domainID="" 
serverHost="scp-lax.sharktech.net"
username="csadmin-"
password=""

###########################################Settign for VM created via API##################################################
vmName="Bash-Example-VM"
osName="Debian-12*"
flavor="mini+.skylake.lv"
network="public"




##########################################Authentication for a basic user##################################################

authKey=$(curl -ksD - -o /dev/null -H 'Content-Type: application/json' -d ' 
{
  "auth": {
    "identity": {
      "methods": [
        "password"
      ],
      "password": {
        "user": {
          "name": "'${username}'",
          "domain": {
            "name": "'${domainID}'"
          },
          "password": "'${password}'"
        }
      }
    },
    "scope": {
      "project": {
        "name": "'${project}'",
        "domain": {
		  "name": "'${domainID}'"
        }
      }
    }
  }
}' https://${serverHost}:5000/v3/auth/tokens | awk '/X-Subject-Token/ { print $2 }')

if [ -z "$authKey" ]
then
	echo "Authetication  Failed"
	exit 1
fi
echo "AuthKey detected:" ${authKey} 
echo






##############################################################Find OS Image################################################
echo "Looking for OS image:" ${osName}
###Get UUID of images look for anything with a * at the endo fo the name
output=$(curl -ks -H 'Content-Type: application/json' -H 'X-Auth-Token: '${authKey} https://${serverHost}:9292/v2/images?limit=10000); 
#Use jq to find the id

#echo "$output"

imageUUID=$(echo "$output" | jq -r --arg osName "$osName" '.images[] | select(.name == $osName) | .id')

if [ -z "$imageUUID" ]
then
	echo "Failed to find OS image"
	exit 1
fi
## assume we have one image uuid
echo "Found image:" ${imageUUID} 
echo






##############################################################Find Hardware Flavor#########################################

echo "Looking for VM hardware flavor:" ${flavor}
##look for an image Flavor
output=$(curl -ks -H 'Content-Type: application/json' -H 'X-Auth-Token: '${authKey} https://${serverHost}:8774/v2.1/flavors);
# Use jq to find the id
flavorUUID=$(echo "$output" | jq -r --arg flavor "$flavor" '.flavors[] | select(.name == $flavor) | .id')
## assume we have one flavor uuid

if [ -z "$flavorUUID" ]
then
	echo "Failed to find flavor"
	exit 1
fi
echo "Found flavor:" ${flavorUUID} 
echo










##############################################################Find Network#################################################

echo "Looking for network:" ${network}
output=$(curl -ks -H 'Content-Type: application/json' -H 'X-Auth-Token: '${authKey} https://${serverHost}:9696/v2.0/networks);
# Use jq to find the id
networkUUID=$(echo "$output" | jq -r --arg network "$network" '.networks[] | select(.name == $network) | .id')

if [ -z "$networkUUID" ]
then
	echo "Failed to find network"
	exit 1
fi
echo "Found network:"  ${networkUUID}
echo









##############################################################create VM####################################################

echo "Ready hit enter to create the vm..."
read  # This waits for the user to press Enter

echo "Creating VM"
vmcreation=$(curl  -ks -H 'Content-Type: application/json' -H 'X-OpenStack-Nova-API-Version: 2.67' -H 'X-Auth-Token: '${authKey} -d '
	{
	  "server": {
		"name": "'${vmName}'",
		"flavorRef": "'${flavorUUID}'",
		"networks": [
		  {
			"uuid": "'${networkUUID}'"
		  }
		],
		"block_device_mapping_v2": [
		  {
			"boot_index": "0",
			"uuid": "'${imageUUID}'",
			"source_type": "image",
			"volume_size": "70",
			"destination_type": "volume",
			"delete_on_termination": true
		  }
		]
	  }
	}' https://${serverHost}:8774/v2.1/servers 
)

# Use jq to extract the id of the vm we just created
vmUUID=$(echo "$vmcreation" | jq -r '.server.id')
	
if [ -z "$vmUUID" ]
then
	echo "Vm Creation Failed "
	exit 1
fi	
	
echo "VM created"
echo "VM uuid:" ${vmUUID}
echo





echo "VMINFO:" ${network}
output=$(curl -ks -H 'Content-Type: application/json' -H 'X-Auth-Token: '${authKey} https://${serverHost}:8774/v2.1/servers/);

echo ${output}



##############################################################Delete VM####################################################

echo "Press Enter to delete the Vm that was just created..."
read  # This waits for the user to press Enter

output=$(curl -ks -X DELETE -H 'Content-Type: application/json' -H 'X-Auth-Token: '${authKey} https://${serverHost}:8774/v2.1/servers/${vmUUID});

# Check if the output is empty
if [ -z "$output" ]; then
  echo "VM Removed"
else
  echo "VM Was not Removed"
  echo ${output} | jq
fi
