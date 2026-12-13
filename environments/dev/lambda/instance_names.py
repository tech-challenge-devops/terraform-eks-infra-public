"""Dá nome às instâncias EC2 do cluster quando elas sobem.

Nome: <cluster>-<tipo>-<ip-com-hifens>, por exemplo tech-challenge-eks-dev-karpenter-10-0-49-96.
tipo = karpenter (nós criados pelo Karpenter) ou ng (node group gerenciado).
Também grava a tag PrivateIp. Chamado pelo EventBridge quando uma instância passa a "running"
e, com {"action": "backfill"}, para nomear as que já existem.
"""
import os

import boto3

CLUSTER = os.environ["CLUSTER_NAME"]
ec2 = boto3.client("ec2")


def kind_of(tags):
    if "karpenter.sh/nodepool" in tags or "karpenter.sh/nodeclaim" in tags:
        return "karpenter"
    return "ng"


def name_instance(instance):
    tags = {t["Key"]: t["Value"] for t in instance.get("Tags", [])}
    # Só instâncias deste cluster (node group ou Karpenter marcam kubernetes.io/cluster/<nome>).
    if f"kubernetes.io/cluster/{CLUSTER}" not in tags:
        return None
    ip = instance.get("PrivateIpAddress")
    if not ip:
        return None
    name = f"{CLUSTER}-{kind_of(tags)}-{ip.replace('.', '-')}"
    if tags.get("Name") == name:
        return None
    ec2.create_tags(
        Resources=[instance["InstanceId"]],
        Tags=[{"Key": "Name", "Value": name}, {"Key": "PrivateIp", "Value": ip}],
    )
    print(f"{instance['InstanceId']}: {name}")
    return name


def describe(ids=None):
    kwargs = {"Filters": [{"Name": "instance-state-name", "Values": ["running", "pending"]},
                          {"Name": "tag-key", "Values": [f"kubernetes.io/cluster/{CLUSTER}"]}]}
    if ids:
        kwargs = {"InstanceIds": ids}
    paginator = ec2.get_paginator("describe_instances")
    for page in paginator.paginate(**kwargs):
        for reservation in page["Reservations"]:
            yield from reservation["Instances"]


def handler(event, context):
    if event.get("action") == "backfill":
        names = [name_instance(i) for i in describe()]
    else:
        instance_id = event.get("detail", {}).get("instance-id")
        if not instance_id:
            return {"named": []}
        names = [name_instance(i) for i in describe([instance_id])]
    return {"named": [n for n in names if n]}
